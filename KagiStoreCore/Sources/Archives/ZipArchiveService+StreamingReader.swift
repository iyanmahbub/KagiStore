// Copyright (c) KagiStore. All rights reserved.

import CCompression
import Foundation
import KagiFoundation

// MARK: - File-backed streaming extraction

private struct StreamingExtractionContext {
    let input: FileHandle
    let fileSize: UInt64
    let directory: ZipArchiveService.CentralDirectory
    let destinationDirectory: URL
    let resolvedRoot: String
    let maximumUncompressedBytes: Int64
    let fileManager: FileManager
    let control: ZipArchiveService.ExtractionControl?
    let onEntryProgress: (@Sendable (Int, Int) -> Void)?
}

private struct StreamingEndRecord {
    let offset: UInt64
    let bytes: [UInt8]
    let index: Int
    let locator: [UInt8]?

    var locatorOffset: UInt64 { offset >= 20 ? offset - 20 : UInt64.max }
}

extension ZipArchiveService {
    /// Reads names and sizes by walking the central directory with bounded, file-backed I/O.
    /// Entry payloads are never loaded or extracted by this method.
    public static func listEntriesStreaming(at archiveURL: URL) throws -> [EntryMetadata] {
        guard archiveURL.isFileURL else {
            throw KagiError.invalidInput("A local ZIP archive URL is required.")
        }
        let input = try FileHandle(forReadingFrom: archiveURL)
        defer { try? input.close() }
        let fileSize = try input.seekToEnd()
        guard fileSize >= 22 else {
            throw KagiError.invalidInput("Archive is too small to be a valid ZIP file.")
        }
        let directory = try streamingCentralDirectory(in: input, fileSize: fileSize)
        guard directory.size <= Self.maximumStreamingCentralDirectoryBytes else {
            throw KagiError.invalidInput("ZIP central directory exceeds the bounded metadata inspection limit.")
        }
        guard directory.entryCount <= Self.maximumArchiveEntryCount,
              directory.entryCount <= directory.size / 46 else {
            throw KagiError.invalidInput("ZIP central directory has an invalid or excessive entry count.")
        }
        var entries: [EntryMetadata] = []
        entries.reserveCapacity(directory.entryCount)
        var cursor = 0
        for _ in 0..<directory.entryCount {
            let record = try readCentralRecord(
                from: input,
                cursor: &cursor,
                directory: directory,
                fileSize: fileSize
            )
            let isDirectory = record.name.hasSuffix("/")
            let mode = UInt16((record.externalAttributes >> 16) & 0xFFFF)
            entries.append(EntryMetadata(
                path: record.name,
                uncompressedSize: Int64(record.uncompressedSize),
                posixPermissions: mode == 0 ? (isDirectory ? 0o755 : 0o644) : mode & 0o777,
                isDirectory: isDirectory
            ))
        }
        guard cursor <= directory.size else {
            throw KagiError.invalidInput("ZIP central directory bounds are invalid.")
        }
        return entries
    }

    /// Reads only selected entries, decoding each through a temporary file so compressed payloads
    /// are streamed from the archive. `matchingPaths` uses case-insensitive archive paths.
    public static func readEntriesStreaming(
        at archiveURL: URL,
        matchingPaths: Set<String>,
        maximumUncompressedBytes: Int64 = ZipArchiveService.maximumStreamingEntryReadBytes
    ) throws -> [Entry] {
        guard archiveURL.isFileURL, maximumUncompressedBytes >= 0 else {
            throw KagiError.invalidInput("A local ZIP archive and non-negative read limit are required.")
        }
        let input = try FileHandle(forReadingFrom: archiveURL)
        defer { try? input.close() }
        let fileSize = try input.seekToEnd()
        guard fileSize >= 22 else {
            throw KagiError.invalidInput("Archive is too small to be a valid ZIP file.")
        }
        let directory = try streamingCentralDirectory(in: input, fileSize: fileSize)
        try validateStreamingDirectory(directory)
        return try readSelectedEntries(
            in: input,
            directory: directory,
            fileSize: fileSize,
            matchingPaths: Set(matchingPaths.map { $0.lowercased() }),
            maximumUncompressedBytes: maximumUncompressedBytes
        )
    }

    private static func validateStreamingDirectory(_ directory: CentralDirectory) throws {
        guard directory.entryCount <= Self.maximumArchiveEntryCount,
              directory.entryCount <= directory.size / 46 else {
            throw KagiError.invalidInput("ZIP central directory has an invalid or excessive entry count.")
        }
    }

    private static func readSelectedEntries(
        in input: FileHandle,
        directory: CentralDirectory,
        fileSize: UInt64,
        matchingPaths: Set<String>,
        maximumUncompressedBytes: Int64
    ) throws -> [Entry] {
        var entries: [Entry] = []
        var totalUncompressedBytes: Int64 = 0
        var cursor = 0
        for _ in 0..<directory.entryCount {
            let record = try readCentralRecord(
                from: input,
                cursor: &cursor,
                directory: directory,
                fileSize: fileSize
            )
            guard matchingPaths.contains(record.name.lowercased()), !record.name.hasSuffix("/") else { continue }
            let entrySize = Int64(record.uncompressedSize)
            guard entrySize <= maximumUncompressedBytes - totalUncompressedBytes else {
                throw KagiError.invalidInput("Selected ZIP entries exceed the allowed in-memory read size.")
            }
            totalUncompressedBytes += entrySize
            entries.append(try readSelectedEntry(record, in: input, fileSize: fileSize))
        }
        guard cursor <= directory.size else {
            throw KagiError.invalidInput("ZIP central directory bounds are invalid.")
        }
        return entries
    }

    private static func readSelectedEntry(
        _ record: CentralRecord,
        in input: FileHandle,
        fileSize: UInt64
    ) throws -> Entry {
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZipEntry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        guard FileManager.default.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw KagiError.storage("Could not create a temporary file for ZIP entry reading.")
        }
        let output = try FileHandle(forWritingTo: temporaryURL)
        let actualSize: Int64
        do {
            let payloadOffset = try localPayloadOffset(for: record, in: input, fileSize: fileSize)
            actualSize = try streamPayload(record, payloadOffset: payloadOffset, to: output, input: input)
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
        guard actualSize == Int64(record.uncompressedSize) else {
            throw KagiError.invalidInput("ZIP entry size does not match its declared uncompressed size.")
        }
        let data = try Data(contentsOf: temporaryURL, options: [.mappedIfSafe])
        let mode = UInt16((record.externalAttributes >> 16) & 0xFFFF)
        return Entry(path: record.name, data: data, posixPermissions: mode == 0 ? 0o644 : mode & 0o777)
    }

    static func extractArchiveStreaming(
        at archiveURL: URL,
        to destinationDirectory: URL,
        maximumUncompressedBytes: Int64,
        fileManager: FileManager,
        control: ExtractionControl? = nil,
        onEntryProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws {
        guard archiveURL.isFileURL, maximumUncompressedBytes >= 0 else {
            throw KagiError.invalidInput("A local ZIP archive and non-negative extraction limit are required.")
        }
        let input = try FileHandle(forReadingFrom: archiveURL)
        defer { try? input.close() }
        let fileSize = try input.seekToEnd()
        guard fileSize >= 22, fileSize <= UInt64(Int.max) else {
            throw KagiError.invalidInput("Archive is too small or too large to be a valid ZIP file.")
        }
        let directory = try streamingCentralDirectory(in: input, fileSize: fileSize)
        guard directory.entryCount <= Self.maximumArchiveEntryCount else {
            throw KagiError.invalidInput("ZIP central directory has an invalid entry count.")
        }
        if control != nil, fileManager.fileExists(atPath: destinationDirectory.path) {
            throw KagiError.invalidInput("Cancellable ZIP extraction requires a new staging directory.")
        }
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let resolvedDestination = destinationDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let context = StreamingExtractionContext(
            input: input,
            fileSize: fileSize,
            directory: directory,
            destinationDirectory: resolvedDestination,
            resolvedRoot: resolvedDestination.path,
            maximumUncompressedBytes: maximumUncompressedBytes,
            fileManager: fileManager,
            control: control,
            onEntryProgress: onEntryProgress
        )
        do {
            try extractStreamingEntries(using: context)
        } catch is CancellationError {
            try? fileManager.removeItem(at: destinationDirectory)
            throw CancellationError()
        }
    }

    private static func extractStreamingEntries(using context: StreamingExtractionContext) throws {
        var cursor = 0
        var totalUncompressedBytes: Int64 = 0
        for index in 0..<context.directory.entryCount {
            try context.control?.waitUntilResumed()
            let record = try readCentralRecord(
                from: context.input,
                cursor: &cursor,
                directory: context.directory,
                fileSize: context.fileSize
            )
            let declaredSize = Int64(record.uncompressedSize)
            guard declaredSize <= context.maximumUncompressedBytes - totalUncompressedBytes else {
                throw KagiError.invalidInput("ZIP bundle exceeds the allowed decompressed size.")
            }
            totalUncompressedBytes += declaredSize
            try extractStreamingEntry(record, using: context)
            context.onEntryProgress?(index + 1, context.directory.entryCount)
        }
        guard cursor <= context.directory.size else {
            throw KagiError.invalidInput("ZIP central directory bounds are invalid.")
        }
    }

    private static func extractStreamingEntry(
        _ record: CentralRecord,
        using context: StreamingExtractionContext
    ) throws {
        guard let relativePath = sanitizeRelativePath(record.name), !relativePath.isEmpty else {
            throw KagiError.invalidInput("Archive contains an unsafe path: \(record.name)")
        }
        let targetURL = relativePath.split(separator: "/").reduce(context.destinationDirectory.standardizedFileURL) {
            $0.appendingPathComponent(String($1))
        }.standardizedFileURL
        guard isContained(targetURL.resolvingSymlinksInPath().path, in: context.resolvedRoot) else {
            throw KagiError.invalidInput("Archive contains an unsafe path: \(record.name)")
        }
        let posixMode = UInt16((record.externalAttributes >> 16) & 0xFFFF)
        guard posixMode & 0xF000 != 0xA000 else {
            throw KagiError.invalidInput("ZIP symbolic-link entries are not supported.")
        }
        if record.name.hasSuffix("/") {
            guard record.uncompressedSize == 0, record.compressedSize == 0 else {
                throw KagiError.invalidInput("ZIP directory entry contains unexpected payload data.")
            }
            try context.fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
            try validateResolvedPath(targetURL, recordName: record.name, context: context)
            return
        }
        let parentURL = targetURL.deletingLastPathComponent()
        try context.fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
        try validateResolvedPath(parentURL, recordName: record.name, context: context)
        try writeStreamingEntry(record, at: targetURL, posixMode: posixMode, using: context)
    }

    private static func isContained(_ path: String, in root: String) -> Bool {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path == root || path.hasPrefix(prefix)
    }

    private static func validateResolvedPath(
        _ url: URL,
        recordName: String,
        context: StreamingExtractionContext
    ) throws {
        guard isContained(url.resolvingSymlinksInPath().path, in: context.resolvedRoot) else {
            throw KagiError.invalidInput("Archive contains an unsafe path: \(recordName)")
        }
    }

    private static func writeStreamingEntry(
        _ record: CentralRecord,
        at targetURL: URL,
        posixMode: UInt16,
        using context: StreamingExtractionContext
    ) throws {
        guard context.fileManager.createFile(atPath: targetURL.path, contents: nil) else {
            throw KagiError.storage(
                "Could not create extracted archive file at \(targetURL.path); the filesystem refused the create request."
            )
        }
        let output = try FileHandle(forWritingTo: targetURL)
        defer { try? output.close() }
        let payloadOffset = try localPayloadOffset(for: record, in: context.input, fileSize: context.fileSize)
        let actualSize = try streamPayload(record, payloadOffset: payloadOffset, to: output, input: context.input)
        guard actualSize == Int64(record.uncompressedSize) else {
            throw KagiError.invalidInput("ZIP entry size does not match its declared uncompressed size.")
        }
        let permissions = safePOSIXPermissions(posixMode, fallback: 0o644)
        do {
            try context.fileManager.setAttributes(
                [.posixPermissions: permissions],
                ofItemAtPath: targetURL.path
            )
        } catch {
            throw archiveFileSystemError("Could not apply file permissions for \(record.name)", error: error)
        }
    }

    /// Keeps ordinary read, write and execute bits but deliberately strips setuid, setgid and sticky bits.
    private static func safePOSIXPermissions(_ mode: UInt16, fallback: Int) -> Int {
        mode == 0 ? fallback : Int(mode & 0o777)
    }

    private static func archiveFileSystemError(_ operation: String, error: any Error) -> KagiError {
        let nsError = error as NSError
        let posixCode = nsError.domain == NSPOSIXErrorDomain ? " (POSIX errno \(nsError.code))" : ""
        return .storage("\(operation)\(posixCode): \(nsError.localizedDescription)")
    }

    private static func streamPayload(
        _ record: CentralRecord,
        payloadOffset: UInt64,
        to output: FileHandle,
        input: FileHandle
    ) throws -> Int64 {
        switch record.compressionMethod {
        case 0:
            guard record.compressedSize == record.uncompressedSize else {
                throw KagiError.invalidInput("Stored ZIP entry has inconsistent size metadata.")
            }
            return try copyFileRegion(from: input, offset: payloadOffset, length: record.compressedSize, to: output)
        case 8:
            return try inflateFileRegion(record, offset: payloadOffset, input: input, output: output)
        default:
            throw KagiError.invalidInput("Unsupported ZIP compression method \(record.compressionMethod).")
        }
    }

    private static func inflateFileRegion(
        _ record: CentralRecord,
        offset: UInt64,
        input: FileHandle,
        output: FileHandle
    ) throws -> Int64 {
        var decoded: UInt64 = 0
        let status = kagi_compression_decode_fd_region(
            Int32(input.fileDescriptor),
            offset,
            UInt64(record.compressedSize),
            Int32(output.fileDescriptor),
            UInt64(record.uncompressedSize),
            &decoded
        )
        guard status == 0 else {
            let detail = status == -3
                ? "ZIP bundle exceeds the allowed decompressed size."
                : "Failed to stream a compressed ZIP entry."
            throw KagiError.invalidInput(detail)
        }
        guard decoded <= UInt64(Int64.max) else {
            throw KagiError.invalidInput("ZIP entry exceeds the supported file size.")
        }
        return Int64(decoded)
    }

    private static func streamingCentralDirectory(
        in input: FileHandle,
        fileSize: UInt64
    ) throws -> CentralDirectory {
        let endRecord = try findStreamingEndRecord(in: input, fileSize: fileSize)
        let legacyCount = Int(readUInt16(endRecord.bytes, endRecord.index + 10))
        let legacySize = UInt64(readUInt32(endRecord.bytes, endRecord.index + 12))
        let legacyOffset = UInt64(readUInt32(endRecord.bytes, endRecord.index + 16))
        let requiresZIP64 = legacyCount == Int(UInt16.max)
            || legacySize == UInt64(UInt32.max)
            || legacyOffset == UInt64(UInt32.max)
        let directory: CentralDirectory
        if requiresZIP64 || endRecord.locator != nil {
            guard let locator = endRecord.locator else {
                throw KagiError.invalidInput("Corrupt ZIP64 locator.")
            }
            directory = try parseZIP64Directory(
                locator,
                locatorOffset: endRecord.locatorOffset,
                input: input,
                fileSize: fileSize
            )
        } else {
            directory = try parseLegacyDirectory(
                entryCount: legacyCount,
                size: legacySize,
                offset: legacyOffset,
                fileSize: fileSize
            )
        }
        guard directory.entryCount >= 0, directory.entryCount <= directory.size / 46 else {
            throw KagiError.invalidInput("ZIP central directory is too small for its declared entries.")
        }
        return directory
    }

    private static func findStreamingEndRecord(in input: FileHandle, fileSize: UInt64) throws -> StreamingEndRecord {
        let tailSize = Int(min(fileSize, 65_557))
        let tailOffset = fileSize - UInt64(tailSize)
        let bytes = [UInt8](try readFileRange(input, offset: tailOffset, count: tailSize))
        guard let index = endRecordIndex(in: bytes) else {
            throw KagiError.invalidInput("Missing ZIP End of Central Directory record.")
        }
        let offset = tailOffset + UInt64(index)
        let locator: [UInt8]?
        if offset >= 20 {
            let candidate = [UInt8](try readFileRange(input, offset: offset - 20, count: 20))
            locator = readUInt32(candidate, 0) == 0x07064B50 ? candidate : nil
        } else {
            locator = nil
        }
        return StreamingEndRecord(offset: offset, bytes: bytes, index: index, locator: locator)
    }

    private static func endRecordIndex(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        for index in stride(from: bytes.count - 22, through: 0, by: -1) {
            if bytes[index] == 0x50, bytes[index + 1] == 0x4B,
               bytes[index + 2] == 0x05, bytes[index + 3] == 0x06,
               index + 22 <= bytes.count,
               Int(readUInt16(bytes, index + 20)) == bytes.count - index - 22 {
                return index
            }
        }
        return nil
    }

    private static func parseLegacyDirectory(
        entryCount: Int,
        size: UInt64,
        offset: UInt64,
        fileSize: UInt64
    ) throws -> CentralDirectory {
        guard offset <= fileSize, size <= fileSize - offset else {
            throw KagiError.invalidInput("Corrupt ZIP central directory bounds.")
        }
        return CentralDirectory(entryCount: entryCount, offset: Int(offset), size: Int(size))
    }

    private static func parseZIP64Directory(
        _ locator: [UInt8],
        locatorOffset: UInt64,
        input: FileHandle,
        fileSize: UInt64
    ) throws -> CentralDirectory {
        guard readUInt32(locator, 4) == 0, readUInt32(locator, 16) == 1 else {
            throw KagiError.invalidInput("Corrupt ZIP64 locator.")
        }
        let recordOffset = readUInt64(locator, 8)
        guard recordOffset <= fileSize, fileSize - recordOffset >= 56,
              locatorOffset >= recordOffset + 56 else {
            throw KagiError.invalidInput("Corrupt ZIP64 end-of-central-directory bounds.")
        }
        let record = [UInt8](try readFileRange(input, offset: recordOffset, count: 56))
        guard readUInt32(record, 0) == 0x06064B50,
              readUInt64(record, 4) >= 44,
              readUInt32(record, 16) == 0,
              readUInt32(record, 20) == 0 else {
            throw KagiError.invalidInput("Corrupt ZIP64 end-of-central-directory record.")
        }
        let entriesOnDisk = readUInt64(record, 24)
        let entryCount = readUInt64(record, 32)
        let size = readUInt64(record, 40)
        let offset = readUInt64(record, 48)
        guard entriesOnDisk == entryCount,
              entryCount <= UInt64(Int.max),
              size <= UInt64(Int.max),
              offset <= fileSize,
              size <= fileSize - offset else {
            throw KagiError.invalidInput("ZIP64 central directory bounds are invalid.")
        }
        return CentralDirectory(entryCount: Int(entryCount), offset: Int(offset), size: Int(size))
    }

    private static func readCentralRecord(
        from input: FileHandle,
        cursor: inout Int,
        directory: CentralDirectory,
        fileSize: UInt64
    ) throws -> CentralRecord {
        guard cursor >= 0, directory.size >= 46, cursor <= directory.size - 46 else {
            throw KagiError.invalidInput("Corrupt ZIP central directory entry.")
        }
        let absoluteOffset = UInt64(directory.offset + cursor)
        let header = try readFileRange(input, offset: absoluteOffset, count: 46)
        let headerBytes = [UInt8](header)
        guard readUInt32(headerBytes, 0) == 0x02014B50 else {
            throw KagiError.invalidInput("Corrupt ZIP central directory entry.")
        }
        let variableSize = Int(readUInt16(headerBytes, 28))
            + Int(readUInt16(headerBytes, 30))
            + Int(readUInt16(headerBytes, 32))
        let recordSize = 46 + variableSize
        guard recordSize <= directory.size - cursor else {
            throw KagiError.invalidInput("Corrupt ZIP central directory entry length.")
        }
        let recordBytes = [UInt8](try readFileRange(input, offset: absoluteOffset, count: recordSize))
        var recordCursor = 0
        let singleRecordDirectory = CentralDirectory(entryCount: 1, offset: 0, size: recordSize)
        let record = try readCentralRecord(
            in: recordBytes,
            cursor: &recordCursor,
            directory: singleRecordDirectory
        )
        guard recordCursor == recordSize,
              UInt64(record.localHeaderOffset) <= fileSize,
              UInt64(record.compressedSize) <= fileSize else {
            throw KagiError.invalidInput("ZIP local entry bounds are invalid.")
        }
        cursor += recordSize
        return record
    }

    private static func localPayloadOffset(
        for record: CentralRecord,
        in input: FileHandle,
        fileSize: UInt64
    ) throws -> UInt64 {
        let localOffset = UInt64(record.localHeaderOffset)
        guard localOffset <= fileSize, fileSize - localOffset >= 30 else {
            throw KagiError.invalidInput("Corrupt ZIP local file header.")
        }
        let header = [UInt8](try readFileRange(input, offset: localOffset, count: 30))
        guard readUInt32(header, 0) == 0x04034B50 else {
            throw KagiError.invalidInput("Corrupt ZIP local file header.")
        }
        let nameLength = UInt64(readUInt16(header, 26))
        let extraLength = UInt64(readUInt16(header, 28))
        let payloadOffset = localOffset + 30 + nameLength + extraLength
        let compressedSize = UInt64(record.compressedSize)
        guard payloadOffset <= fileSize, compressedSize <= fileSize - payloadOffset else {
            throw KagiError.invalidInput("Truncated ZIP entry payload.")
        }
        return payloadOffset
    }

    private static func copyFileRegion(
        from input: FileHandle,
        offset: UInt64,
        length: Int,
        to output: FileHandle
    ) throws -> Int64 {
        try input.seek(toOffset: offset)
        var remaining = length
        var copied: Int64 = 0
        while remaining > 0 {
            let chunk = try input.read(upToCount: min(64 * 1_024, remaining)) ?? Data()
            guard !chunk.isEmpty else {
                throw KagiError.invalidInput("Truncated stored ZIP entry payload.")
            }
            try output.write(contentsOf: chunk)
            remaining -= chunk.count
            copied += Int64(chunk.count)
        }
        return copied
    }

    private static func readFileRange(_ file: FileHandle, offset: UInt64, count: Int) throws -> Data {
        guard count >= 0 else {
            throw KagiError.invalidInput("ZIP archive read length cannot be negative.")
        }
        try file.seek(toOffset: offset)
        var data = Data()
        data.reserveCapacity(count)
        while data.count < count {
            let remaining = count - data.count
            guard let chunk = try file.read(upToCount: remaining), !chunk.isEmpty else {
                throw KagiError.invalidInput("Unexpected end of ZIP archive.")
            }
            data.append(chunk)
        }
        return data
    }
}
