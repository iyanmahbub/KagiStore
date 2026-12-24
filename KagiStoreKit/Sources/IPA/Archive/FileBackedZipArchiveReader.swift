//
//  FileBackedZipArchiveReader.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CCompression
import Foundation

/// File-backed ZIP reader for large IPA/TIPA packages.
///
/// The central directory is bounded metadata (64 MiB maximum); member payloads
/// are copied or inflated in 64 KiB chunks directly to staging files. Unlike
/// `ZipArchiveReader`, this type never materializes the archive or an expanded
/// member as a whole `Data` value.
public struct FileBackedZipArchiveReader: Sendable {
    public struct Entry: Sendable, Equatable {
        public let name: String
        public let compressedSize: Int64
        public let uncompressedSize: Int64
        public let checksum: UInt32
        public let compressionMethod: UInt16
        public let localHeaderOffset: UInt64
        public let externalAttributes: UInt32
        public let isDirectory: Bool
        public let isSymbolicLink: Bool
    }

    public enum ReaderError: Error, Equatable {
        case invalidArchive(String)
        case storage(String)
        case cancelled
    }

    private struct DirectoryBounds {
        let offset: UInt64
        let size: UInt64
        let count: UInt64
    }

    private let archiveURL: URL
    private let centralDirectoryOffset: UInt64
    public let entries: [Entry]
    /// Compatibility alias for archive consumers that use the in-memory reader API.
    public var allEntries: [Entry] { entries }
    public static let maximumCentralDirectoryBytes: UInt64 = 64 * 1_024 * 1_024
    public static let maximumEntryCount: UInt64 = 250_000

    public init(contentsOf url: URL) throws {
        guard url.isFileURL else { throw ReaderError.invalidArchive("A local ZIP file is required.") }
        let input: FileHandle
        do { input = try FileHandle(forReadingFrom: url) } catch {
            throw ReaderError.storage("Could not open ZIP archive: \(error.localizedDescription)")
        }
        defer { try? input.close() }
        let fileSize = try input.seekToEnd()
        guard fileSize >= 22 else { throw ReaderError.invalidArchive("Archive is too small to be a ZIP file.") }
        let bounds = try Self.findDirectory(in: input, fileSize: fileSize)
        guard bounds.size <= Self.maximumCentralDirectoryBytes,
            bounds.count <= Self.maximumEntryCount,
            bounds.count <= bounds.size / 46,
            bounds.offset <= fileSize,
            bounds.size <= fileSize - bounds.offset
        else {
            throw ReaderError.invalidArchive("ZIP central directory exceeds safe metadata bounds.")
        }
        var parsed: [Entry] = []
        parsed.reserveCapacity(Int(bounds.count))
        var cursor: UInt64 = 0
        for _ in 0..<bounds.count {
            let entry = try Self.readEntry(input, cursor: &cursor, bounds: bounds, fileSize: fileSize)
            parsed.append(entry)
        }
        guard cursor == bounds.size else { throw ReaderError.invalidArchive("ZIP directory bounds are invalid.") }
        self.archiveURL = url
        self.centralDirectoryOffset = bounds.offset
        self.entries = parsed
    }

    /// Extracts members below `prefix` into a new staging directory.
    /// Limits and paths are checked before any output is created. Pause and
    /// cancellation are observed between members; each individual member is
    /// streamed through bounded buffers.
    public func extract(
        prefix: String = "",
        to destination: URL,
        limits: ArchiveExtractionLimits = .standard,
        control: ArchiveExtractionControl? = nil,
        onEntryProgress: (@Sendable (Int, Int) -> Void)? = nil,
        cancellationCheck: @Sendable () throws -> Void = {}
    ) throws {
        try extractImplementation(
            prefix: prefix, to: destination, limits: limits, control: control,
            onEntryProgress: onEntryProgress, cancellationCheck: cancellationCheck,
            resumeCompletedNames: nil, onEntryCompleted: nil)
    }

    /// Continues extraction in a caller-owned private staging directory.
    /// Completed names are not trusted: each is matched to this archive and its
    /// existing regular file is rechecked for declared size and CRC before skip.
    public func resumeExtraction(
        prefix: String = "",
        to destination: URL,
        completedEntryNames: Set<String>,
        limits: ArchiveExtractionLimits = .standard,
        control: ArchiveExtractionControl? = nil,
        onEntryProgress: (@Sendable (Int, Int) -> Void)? = nil,
        onEntryCompleted: @escaping @Sendable (String) throws -> Void
    ) throws {
        try extractImplementation(
            prefix: prefix, to: destination, limits: limits, control: control,
            onEntryProgress: onEntryProgress, cancellationCheck: {},
            resumeCompletedNames: completedEntryNames, onEntryCompleted: onEntryCompleted)
    }

    private func extractImplementation(
        prefix: String,
        to destination: URL,
        limits: ArchiveExtractionLimits,
        control: ArchiveExtractionControl?,
        onEntryProgress: (@Sendable (Int, Int) -> Void)?,
        cancellationCheck: @Sendable () throws -> Void,
        resumeCompletedNames: Set<String>?,
        onEntryCompleted: (@Sendable (String) throws -> Void)?
    ) throws {
        guard destination.isFileURL,
            limits.maximumEntryCount >= 0,
            limits.maximumEntryBytes >= 0,
            limits.maximumTotalBytes >= 0,
            limits.minimumFreeBytes >= 0
        else {
            throw ReaderError.invalidArchive("Invalid archive destination or extraction limits.")
        }
        let candidates = entries.filter { entry in
            entry.name.hasPrefix(prefix)
                && entry.name.count > prefix.count
                && entry.name != "__MACOSX"
                && !entry.name.hasPrefix("__MACOSX/")
                && !entry.name.contains("/__MACOSX/")
        }
        guard Int64(candidates.count) <= limits.maximumEntryCount else {
            throw ReaderError.invalidArchive("Archive exceeds the entry-count limit.")
        }
        var totalBytes: Int64 = 0
        var pendingBytes: Int64 = 0
        for entry in candidates where !entry.isDirectory {
            guard entry.uncompressedSize >= 0,
                entry.uncompressedSize <= limits.maximumEntryBytes
            else {
                throw ReaderError.invalidArchive("Archive entry exceeds the per-file size limit: \(entry.name)")
            }
            let (sum, overflow) = totalBytes.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, sum <= limits.maximumTotalBytes else {
                throw ReaderError.invalidArchive("Archive exceeds the aggregate expanded-size limit.")
            }
            totalBytes = sum
            if resumeCompletedNames?.contains(entry.name) != true {
                let (pending, pendingOverflow) = pendingBytes.addingReportingOverflow(entry.uncompressedSize)
                guard !pendingOverflow else {
                    throw ReaderError.invalidArchive("Pending extraction size overflowed.")
                }
                pendingBytes = pending
            }
        }
        var canonicalPaths = Set<String>()
        var filePaths = Set<String>()
        var ancestorPaths = Set<String>()
        let candidateFiles = Set(candidates.filter { !$0.isDirectory }.map(\.name))
        if let resumeCompletedNames,
            !resumeCompletedNames.isSubset(of: candidateFiles)
        {
            throw ReaderError.invalidArchive("Checkpoint lists members that are not files in this archive.")
        }
        for entry in candidates {
            let relative = String(entry.name.dropFirst(prefix.count))
            guard ArchivePathGuard.isSafe(relative), !entry.isSymbolicLink else {
                throw ReaderError.invalidArchive("Unsafe or symbolic-link archive entry: \(entry.name)")
            }
            let path = entry.isDirectory ? String(relative.dropLast()) : relative
            let canonical = path.precomposedStringWithCanonicalMapping.lowercased()
            guard canonicalPaths.insert(canonical).inserted else {
                throw ReaderError.invalidArchive("Archive contains duplicate or case-conflicting extraction paths: \(relative)")
            }
            if !entry.isDirectory { filePaths.insert(canonical) }
            let components = path.split(separator: "/")
            if components.count > 1 {
                var parent = ""
                for component in components.dropLast() {
                    parent = parent.isEmpty ? String(component) : parent + "/" + component
                    ancestorPaths.insert(parent.precomposedStringWithCanonicalMapping.lowercased())
                }
            }
            guard entry.compressionMethod == 0 || entry.compressionMethod == 8 else {
                throw ReaderError.invalidArchive("Unsupported ZIP compression method \(entry.compressionMethod).")
            }
            if entry.isDirectory, entry.uncompressedSize != 0 {
                throw ReaderError.invalidArchive("Directory entry contains payload data: \(entry.name)")
            }
        }
        guard filePaths.isDisjoint(with: ancestorPaths) else {
            throw ReaderError.invalidArchive("Archive contains a file/directory path conflict.")
        }
        let (withMargin, overflowA) = pendingBytes.addingReportingOverflow(pendingBytes / 2)
        let (needed, overflowB) = withMargin.addingReportingOverflow(limits.minimumFreeBytes)
        guard !overflowA, !overflowB else {
            throw ReaderError.invalidArchive("Archive disk-space estimate overflowed.")
        }
        let manager = FileManager.default
        let destinationExists = manager.fileExists(atPath: destination.path)
        if let resumeCompletedNames {
            if destinationExists {
                guard Self.isRegularDirectoryWithoutSymlink(destination) else {
                    throw ReaderError.invalidArchive("Resume staging root is not a regular directory.")
                }
            }
        } else if destinationExists {
            throw ReaderError.invalidArchive("Extraction requires a new staging directory.")
        }
        let volume = Self.nearestExistingParent(of: destination, manager: manager)
        let available =
            (try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage) ?? 0
        if available > 0, available < max(needed, limits.minimumFreeBytes) {
            throw ReaderError.storage("Insufficient free space for archive extraction.")
        }

        try control?.waitUntilResumed()
        do { try cancellationCheck() } catch is CancellationError { throw ReaderError.cancelled }
        if !destinationExists {
            do { try manager.createDirectory(at: destination, withIntermediateDirectories: false) } catch {
                throw ReaderError.storage("Could not create extraction staging directory: \(error.localizedDescription)")
            }
        }
        var completed = false
        defer {
            if !completed && resumeCompletedNames == nil {
                try? manager.removeItem(at: destination)
            }
        }
        onEntryProgress?(0, candidates.count)

        let input: FileHandle
        do { input = try FileHandle(forReadingFrom: archiveURL) } catch {
            throw ReaderError.storage("Could not reopen ZIP archive: \(error.localizedDescription)")
        }
        defer { try? input.close() }

        for (index, entry) in candidates.enumerated() {
            try control?.waitUntilResumed()
            do { try cancellationCheck() } catch is CancellationError { throw ReaderError.cancelled }
            let relative = String(entry.name.dropFirst(prefix.count))
            let outputURL = relative.split(separator: "/").reduce(destination.standardizedFileURL) {
                $0.appendingPathComponent(String($1))
            }.standardizedFileURL
            guard Self.isContained(outputURL.path, under: destination.standardizedFileURL.path) else {
                throw ReaderError.invalidArchive("Archive path escaped the staging directory.")
            }
            if entry.isDirectory {
                try Self.ensureSafeDirectory(outputURL, under: destination.standardizedFileURL)
            } else {
                try Self.ensureSafeDirectory(
                    outputURL.deletingLastPathComponent(),
                    under: destination.standardizedFileURL)
            }
            if entry.isDirectory {
                // Directory entries have no payload and are complete once this
                // validated directory exists.
            } else if resumeCompletedNames?.contains(entry.name) == true {
                guard Self.isRegularFileWithoutSymlink(outputURL),
                    let attributes = try? manager.attributesOfItem(atPath: outputURL.path),
                    let actualSize = (attributes[.size] as? NSNumber)?.int64Value,
                    actualSize == entry.uncompressedSize,
                    try Self.checksum(of: outputURL) == entry.checksum
                else {
                    throw ReaderError.invalidArchive("Checkpointed output is missing or failed size/CRC validation: \(entry.name)")
                }
            } else {
                guard !manager.fileExists(atPath: outputURL.path) else {
                    throw ReaderError.invalidArchive("Uncheckpointed extraction output already exists: \(entry.name)")
                }
                let temporaryURL = outputURL.deletingLastPathComponent()
                    .appendingPathComponent(".kagistore-extract-\(UUID().uuidString).partial")
                guard manager.createFile(atPath: temporaryURL.path, contents: nil) else {
                    throw ReaderError.storage("Could not create temporary extraction member.")
                }
                defer { try? manager.removeItem(at: temporaryURL) }
                let output: FileHandle
                do { output = try FileHandle(forWritingTo: temporaryURL) } catch {
                    throw ReaderError.storage("Could not open temporary extraction member: \(error.localizedDescription)")
                }
                let decoded: Int64
                do {
                    decoded = try Self.stream(
                        entry, input: input, output: output,
                        directoryOffset: centralDirectoryOffset,
                        cancellationCheck: cancellationCheck)
                    try output.synchronize()
                    try output.close()
                } catch {
                    try? output.close()
                    throw error
                }
                guard decoded == entry.uncompressedSize else {
                    throw ReaderError.invalidArchive("ZIP member size does not match its declaration: \(entry.name)")
                }
                guard try Self.checksum(of: temporaryURL) == entry.checksum else {
                    throw ReaderError.invalidArchive("ZIP member CRC-32 mismatch: \(entry.name)")
                }
                try manager.moveItem(at: temporaryURL, to: outputURL)
                let mode = UInt16((entry.externalAttributes >> 16) & 0xFFFF)
                let permissions = mode == 0 ? 0o644 : Int(mode & 0o777)
                try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: outputURL.path)
                try onEntryCompleted?(entry.name)
            }
            onEntryProgress?(index + 1, candidates.count)
        }
        completed = true
    }

    /// Reads only selected small members. Payloads are first streamed to a
    /// temporary file; the declared/actual size is checked before returning Data.
    public func readEntry(
        named name: String,
        maximumBytes: Int64,
        allowSymbolicLinkPayload: Bool = false,
        cancellationCheck: () throws -> Void = {}
    ) throws -> Data {
        guard let entry = entries.first(where: { $0.name == name }),
            !entry.isDirectory, (allowSymbolicLinkPayload || !entry.isSymbolicLink),
            entry.compressionMethod == 0 || entry.compressionMethod == 8,
            maximumBytes >= 0,
            entry.uncompressedSize <= maximumBytes,
            entry.uncompressedSize <= Int64(Int.max)
        else {
            throw ReaderError.invalidArchive("Selected ZIP member is missing or exceeds its read budget.")
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("KagiZip-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temp.path, contents: nil) else {
            throw ReaderError.storage("Could not create bounded ZIP member staging file.")
        }
        defer { try? FileManager.default.removeItem(at: temp) }
        let input = try FileHandle(forReadingFrom: archiveURL)
        let output = try FileHandle(forWritingTo: temp)
        defer { try? input.close(); try? output.close() }
        try cancellationCheck()
        let count = try Self.stream(
            entry, input: input, output: output,
            directoryOffset: centralDirectoryOffset,
            cancellationCheck: cancellationCheck)
        try cancellationCheck()
        try output.synchronize()
        guard count == entry.uncompressedSize, try Self.checksum(of: temp) == entry.checksum else {
            throw ReaderError.invalidArchive("Selected ZIP member failed size or CRC validation.")
        }
        return try Data(contentsOf: temp, options: [.mappedIfSafe])
    }

    private static func stream(
        _ entry: Entry, input: FileHandle, output: FileHandle,
        directoryOffset: UInt64,
        cancellationCheck: () throws -> Void
    ) throws -> Int64 {
        let payloadOffset = try payloadOffset(
            for: entry, in: input,
            directoryOffset: directoryOffset)
        if entry.compressionMethod == 0 {
            guard entry.compressedSize == entry.uncompressedSize else {
                throw ReaderError.invalidArchive("Stored ZIP entry has inconsistent sizes.")
            }
            try input.seek(toOffset: payloadOffset)
            var remaining = entry.compressedSize
            var count: Int64 = 0
            while remaining > 0 {
                try cancellationCheck()
                let bytes = try input.read(upToCount: Int(min(64 * 1024, remaining))) ?? Data()
                guard !bytes.isEmpty else { throw ReaderError.invalidArchive("Truncated stored ZIP member.") }
                try output.write(contentsOf: bytes)
                remaining -= Int64(bytes.count)
                count += Int64(bytes.count)
            }
            return count
        }
        var decoded: UInt64 = 0
        let status = kagi_compression_decode_fd_region(
            Int32(input.fileDescriptor), payloadOffset, UInt64(entry.compressedSize),
            Int32(output.fileDescriptor), UInt64(entry.uncompressedSize), &decoded)
        guard status == 0, decoded <= UInt64(Int64.max) else {
            let explanation = status == -3 ? "Decompressed output exceeds declared size." : "Deflate stream failed."
            throw ReaderError.invalidArchive(explanation)
        }
        return Int64(decoded)
    }

    private static func payloadOffset(
        for entry: Entry, in input: FileHandle,
        directoryOffset: UInt64
    ) throws -> UInt64 {
        let offset = entry.localHeaderOffset
        try input.seek(toOffset: offset)
        let header = try readExactly(input, count: 30)
        let bytes = [UInt8](header)
        guard u32(bytes, 0) == 0x04034B50 else {
            throw ReaderError.invalidArchive("Invalid ZIP local header.")
        }
        let flags = u16(bytes, 6)
        let method = u16(bytes, 8)
        guard flags & 0x41 == 0, method == entry.compressionMethod else {
            throw ReaderError.invalidArchive("ZIP local and central headers disagree.")
        }
        let nameLength = Int(u16(bytes, 26))
        let extraLength = Int(u16(bytes, 28))
        let name = try readRange(input, offset: offset + 30, count: nameLength)
        guard
            String(data: name, encoding: .utf8) == entry.name
                || String(data: name, encoding: .isoLatin1) == entry.name
        else {
            throw ReaderError.invalidArchive("ZIP local filename does not match its directory entry.")
        }
        let headerLength = UInt64(30 + nameLength + extraLength)
        let (payload, overflowA) = offset.addingReportingOverflow(headerLength)
        let (end, overflowB) = payload.addingReportingOverflow(UInt64(entry.compressedSize))
        let fileSize = try input.seekToEnd()
        guard !overflowA, !overflowB, end <= fileSize, end <= directoryOffset else {
            throw ReaderError.invalidArchive("ZIP payload bounds are invalid.")
        }
        return payload
    }

    private static func findDirectory(in input: FileHandle, fileSize: UInt64) throws -> DirectoryBounds {
        let tailLength = Int(min(fileSize, 65_557))
        try input.seek(toOffset: fileSize - UInt64(tailLength))
        let tail = [UInt8](try readExactly(input, count: tailLength))
        guard tail.count >= 22 else { throw ReaderError.invalidArchive("Missing ZIP end record.") }
        let eocd: Int? = stride(from: tail.count - 22, through: 0, by: -1).first { index in
            u32(tail, index) == 0x06054B50
                && index + 22 + Int(u16(tail, index + 20)) == tail.count
        }
        guard let eocd else { throw ReaderError.invalidArchive("Missing ZIP end-of-central-directory record.") }
        guard u16(tail, eocd + 4) == 0, u16(tail, eocd + 6) == 0,
            u16(tail, eocd + 8) == u16(tail, eocd + 10)
        else {
            throw ReaderError.invalidArchive("Multi-disk ZIP archives are not supported.")
        }
        let legacyCount = UInt64(u16(tail, eocd + 10))
        let legacySize = UInt64(u32(tail, eocd + 12))
        let legacyOffset = UInt64(u32(tail, eocd + 16))
        let eocdAbsolute = fileSize - UInt64(tailLength) + UInt64(eocd)
        let needs64 =
            legacyCount == UInt64(UInt16.max)
            || legacySize == UInt64(UInt32.max) || legacyOffset == UInt64(UInt32.max)
        let hasZip64Locator: Bool
        if !needs64 && eocdAbsolute >= 20 {
            hasZip64Locator = try readUInt32(at: eocdAbsolute - 20, in: input) == 0x07064B50
        } else {
            hasZip64Locator = false
        }
        if needs64 || hasZip64Locator {
            guard eocdAbsolute >= 20 else { throw ReaderError.invalidArchive("Missing ZIP64 locator.") }
            let locator = [UInt8](try readRange(input, offset: eocdAbsolute - 20, count: 20))
            guard u32(locator, 0) == 0x07064B50, u32(locator, 4) == 0,
                u32(locator, 16) == 1
            else { throw ReaderError.invalidArchive("Invalid ZIP64 locator.") }
            let recordOffset = u64(locator, 8)
            guard recordOffset <= fileSize, fileSize - recordOffset >= 56 else {
                throw ReaderError.invalidArchive("Invalid ZIP64 end record bounds.")
            }
            let record = [UInt8](try readRange(input, offset: recordOffset, count: 56))
            guard u32(record, 0) == 0x06064B50,
                u32(record, 16) == 0, u32(record, 20) == 0,
                u64(record, 24) == u64(record, 32)
            else {
                throw ReaderError.invalidArchive("Invalid ZIP64 end record.")
            }
            return DirectoryBounds(offset: u64(record, 48), size: u64(record, 40), count: u64(record, 32))
        }
        return DirectoryBounds(offset: legacyOffset, size: legacySize, count: legacyCount)
    }

    private static func readEntry(
        _ input: FileHandle, cursor: inout UInt64,
        bounds: DirectoryBounds, fileSize: UInt64
    ) throws -> Entry {
        guard cursor <= bounds.size, bounds.size - cursor >= 46 else {
            throw ReaderError.invalidArchive("Truncated ZIP central-directory entry.")
        }
        let absolute = bounds.offset + cursor
        let fixed = [UInt8](try readRange(input, offset: absolute, count: 46))
        guard u32(fixed, 0) == 0x02014B50 else { throw ReaderError.invalidArchive("Invalid ZIP central-directory signature.") }
        let flags = u16(fixed, 8)
        guard flags & 0x41 == 0 else { throw ReaderError.invalidArchive("Encrypted ZIP entries are unsupported.") }
        let method = u16(fixed, 10)
        let crc = u32(fixed, 16)
        let rawCompressed = u64(UInt32(u32(fixed, 20)))
        let rawUncompressed = u64(UInt32(u32(fixed, 24)))
        let nameLength = Int(u16(fixed, 28))
        let extraLength = Int(u16(fixed, 30))
        let commentLength = Int(u16(fixed, 32))
        let disk = u16(fixed, 34)
        let attributes = u32(fixed, 38)
        let rawOffset = u64(UInt32(u32(fixed, 42)))
        let variableLength = nameLength + extraLength + commentLength
        guard UInt64(46 + variableLength) <= bounds.size - cursor else {
            throw ReaderError.invalidArchive("ZIP central-directory record exceeds its bounds.")
        }
        let variable = [UInt8](try readRange(input, offset: absolute + 46, count: variableLength))
        let nameBytes = variable.prefix(nameLength)
        let name =
            String(bytes: nameBytes, encoding: .utf8)
            ?? String(bytes: nameBytes, encoding: .isoLatin1)
        guard let name, !name.isEmpty else { throw ReaderError.invalidArchive("ZIP filename is invalid.") }
        var compressed = rawCompressed
        var uncompressed = rawUncompressed
        var localOffset = rawOffset
        let needCompressed = u32(fixed, 20) == UInt32.max
        let needUncompressed = u32(fixed, 24) == UInt32.max
        let needOffset = u32(fixed, 42) == UInt32.max
        let needDisk = disk == UInt16.max
        if needCompressed || needUncompressed || needOffset || needDisk {
            let extras = Array(variable[nameLength..<(nameLength + extraLength)])
            var pos = 0
            var found = false
            while pos + 4 <= extras.count {
                let tag = u16(extras, pos); let length = Int(u16(extras, pos + 2)); pos += 4
                guard pos + length <= extras.count else { throw ReaderError.invalidArchive("Malformed ZIP extra field.") }
                if tag == 0x0001 {
                    found = true
                    var x = pos
                    func take64() throws -> UInt64 {
                        guard x + 8 <= pos + length else { throw ReaderError.invalidArchive("Incomplete ZIP64 entry data.") }
                        defer { x += 8 }; return u64(extras, x)
                    }
                    if needUncompressed { uncompressed = try take64() }
                    if needCompressed { compressed = try take64() }
                    if needOffset { localOffset = try take64() }
                    if needDisk {
                        guard x + 4 <= pos + length, u32(extras, x) == 0 else {
                            throw ReaderError.invalidArchive("Multi-disk ZIP64 entry unsupported.")
                        }
                    }
                    break
                }
                pos += length
            }
            guard found else { throw ReaderError.invalidArchive("Missing ZIP64 entry values.") }
        }
        guard disk == 0 || needDisk,
            compressed <= UInt64(Int64.max), uncompressed <= UInt64(Int64.max),
            localOffset < fileSize, compressed <= fileSize
        else {
            throw ReaderError.invalidArchive("ZIP entry size or offset is outside supported bounds.")
        }
        let mode = UInt16((attributes >> 16) & 0xFFFF)
        let entry = Entry(
            name: name, compressedSize: Int64(compressed),
            uncompressedSize: Int64(uncompressed), checksum: crc,
            compressionMethod: method, localHeaderOffset: localOffset,
            externalAttributes: attributes, isDirectory: name.hasSuffix("/"),
            isSymbolicLink: mode & 0o170_000 == 0o120_000)
        cursor += UInt64(46 + variableLength)
        return entry
    }

    private static func checksum(of url: URL) throws -> UInt32 {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var state: UInt32 = 0xFFFF_FFFF
        while let data = try file.read(upToCount: 64 * 1024), !data.isEmpty {
            for byte in data {
                state ^= UInt32(byte)
                for _ in 0..<8 {
                    state = (state & 1) == 1 ? (state >> 1) ^ 0xEDB8_8320 : state >> 1
                }
            }
        }
        return ~state
    }

    private static func nearestExistingParent(of url: URL, manager: FileManager) -> URL {
        var current = url
        while !manager.fileExists(atPath: current.path), current.path != current.deletingLastPathComponent().path {
            current.deleteLastPathComponent()
        }
        return current
    }

    private static func isContained(_ path: String, under root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    private static func isRegularDirectoryWithoutSymlink(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private static func isRegularFileWithoutSymlink(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    /// Creates each component beneath a fixed extraction root without following
    /// a pre-existing symbolic link or accepting a non-directory parent.
    private static func ensureSafeDirectory(_ directory: URL, under root: URL) throws {
        let root = root.standardizedFileURL
        let directory = directory.standardizedFileURL
        guard isContained(directory.path, under: root.path),
            isRegularDirectoryWithoutSymlink(root)
        else {
            throw ReaderError.invalidArchive("Extraction directory is outside a regular staging root.")
        }
        if directory == root { return }
        let relative = String(directory.path.dropFirst(root.path.count + 1))
        var current = root
        for component in relative.split(separator: "/") {
            current.appendPathComponent(String(component), isDirectory: true)
            if FileManager.default.fileExists(atPath: current.path) {
                guard isRegularDirectoryWithoutSymlink(current) else {
                    throw ReaderError.invalidArchive("Extraction path crosses a symbolic link or non-directory.")
                }
            } else {
                do {
                    try FileManager.default.createDirectory(
                        at: current, withIntermediateDirectories: false)
                } catch {
                    throw ReaderError.storage("Could not create extraction directory: \(error.localizedDescription)")
                }
                guard isRegularDirectoryWithoutSymlink(current) else {
                    throw ReaderError.invalidArchive("Created extraction path is not a regular directory.")
                }
            }
        }
    }

    private static func readExactly(_ file: FileHandle, count: Int) throws -> Data {
        try readRange(file, offset: file.offsetInFile, count: count)
    }

    private static func readRange(_ file: FileHandle, offset: UInt64, count: Int) throws -> Data {
        guard count >= 0 else { throw ReaderError.invalidArchive("Negative ZIP read length.") }
        try file.seek(toOffset: offset)
        var out = Data(); out.reserveCapacity(count)
        while out.count < count {
            guard let chunk = try file.read(upToCount: count - out.count), !chunk.isEmpty else {
                throw ReaderError.invalidArchive("Unexpected end of ZIP archive.")
            }
            out.append(chunk)
        }
        return out
    }

    private static func readUInt32(at offset: UInt64, in file: FileHandle) throws -> UInt32 {
        u32([UInt8](try readRange(file, offset: offset, count: 4)), 0)
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 {
        UInt16(b[i]) | UInt16(b[i + 1]) << 8
    }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(u16(b, i)) | UInt32(u16(b, i + 2)) << 16
    }
    private static func u64(_ value: UInt32) -> UInt64 { UInt64(value) }
    private static func u64(_ b: [UInt8], _ i: Int) -> UInt64 {
        UInt64(u32(b, i)) | UInt64(u32(b, i + 4)) << 32
    }
}
