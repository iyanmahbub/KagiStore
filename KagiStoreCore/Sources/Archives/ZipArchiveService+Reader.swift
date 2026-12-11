// Copyright (c) KagiStore. All rights reserved.

import CCompression
import Foundation
import KagiFoundation

extension ZipArchiveService {
    /// Data-backed inspection is intended for small archives. Larger IPA/TIPA files must use the
    /// file-backed streaming APIs so a caller cannot accidentally inflate an entire app into RAM.
    public static let maximumInMemoryArchiveBytes = 128 * 1_024 * 1_024
    public static let maximumInMemoryUncompressedBytes: Int64 = 128 * 1_024 * 1_024
    private static let maximumArchiveEntryCount = 250_000

    public static func readEntries(from data: Data) throws -> [Entry] {
        try readEntries(from: data, maximumUncompressedBytes: maximumInMemoryUncompressedBytes)
    }

    /// Reads archive entries while enforcing an aggregate decompressed-size ceiling when supplied.
    public static func readEntries(
        from data: Data,
        maximumUncompressedBytes: Int64?
    ) throws -> [Entry] {
        guard data.count <= maximumInMemoryArchiveBytes else {
            throw KagiError.invalidInput(
                "Archive is too large for in-memory inspection; use file-backed streaming extraction."
            )
        }
        if let maximumUncompressedBytes, maximumUncompressedBytes < 0 {
            throw KagiError.invalidInput("ZIP decompressed size limit cannot be negative.")
        }
        let limit = min(maximumUncompressedBytes ?? maximumInMemoryUncompressedBytes, maximumInMemoryUncompressedBytes)
        let bytes = [UInt8](data)
        let directory = try centralDirectory(in: bytes)
        guard directory.entryCount <= Self.maximumArchiveEntryCount,
              directory.entryCount <= directory.size / 46 else {
            throw KagiError.invalidInput("ZIP central directory has an invalid or excessive entry count.")
        }
        var entries: [Entry] = []
        entries.reserveCapacity(directory.entryCount)

        var cursor = directory.offset
        var totalUncompressedBytes: Int64 = 0
        for _ in 0..<directory.entryCount {
            let remaining = max(0, limit - totalUncompressedBytes)
            let entry = try readEntry(
                in: bytes,
                data: data,
                cursor: &cursor,
                directory: directory,
                maximumUncompressedBytes: remaining
            )
            totalUncompressedBytes += Int64(entry.data.count)
            entries.append(entry)
        }
        return entries
    }

    /// Bounds of the ZIP central directory, located via the End of Central Directory record.
    struct CentralDirectory {
        let entryCount: Int
        let offset: Int
        let size: Int

        var end: Int { offset + size }
    }

    // swiftlint:disable function_body_length
    /// Scans ZIP end records and resolves ZIP64 bounds when legacy fields are saturated.
    static func centralDirectory(in bytes: [UInt8]) throws -> CentralDirectory {
        guard bytes.count >= 22 else {
            throw KagiError.invalidInput("Archive is too small to be a valid ZIP/IPA file.")
        }
        let minOffset = max(0, bytes.count - 65_557)
        var eocdOffset: Int?
        for index in stride(from: bytes.count - 22, through: minOffset, by: -1) {
            if bytes[index] == 0x50, bytes[index + 1] == 0x4B,
               bytes[index + 2] == 0x05, bytes[index + 3] == 0x06 {
                eocdOffset = index
                break
            }
        }
        guard let eocdOffset else {
            throw KagiError.invalidInput("Missing ZIP End of Central Directory record.")
        }
        let legacyCount = Int(readUInt16(bytes, eocdOffset + 10))
        let legacySize = Int(readUInt32(bytes, eocdOffset + 12))
        let legacyOffset = Int(readUInt32(bytes, eocdOffset + 16))
        let locatorOffset = eocdOffset - 20
        let hasZIP64Locator = locatorOffset >= 0
            && readUInt32(bytes, locatorOffset) == 0x07064B50
        let needsZIP64 = legacyCount == Int(UInt16.max)
            || legacySize == Int(UInt32.max)
            || legacyOffset == Int(UInt32.max)
        if hasZIP64Locator || needsZIP64 {
            guard hasZIP64Locator,
                  readUInt32(bytes, locatorOffset + 4) == 0,
                  readUInt32(bytes, locatorOffset + 16) == 1,
                  let recordOffset = safeInt(readUInt64(bytes, locatorOffset + 8)),
                  locatorOffset >= 56,
                  recordOffset <= locatorOffset - 56,
                  readUInt32(bytes, recordOffset) == 0x06064B50,
                  let recordSize = safeInt(readUInt64(bytes, recordOffset + 4)),
                  recordSize >= 44,
                  recordSize <= locatorOffset - recordOffset - 12,
                  readUInt32(bytes, recordOffset + 16) == 0,
                  readUInt32(bytes, recordOffset + 20) == 0,
                  let entriesOnDisk = safeInt(readUInt64(bytes, recordOffset + 24)),
                  let entryCount = safeInt(readUInt64(bytes, recordOffset + 32)),
                  entriesOnDisk == entryCount,
                  let size = safeInt(readUInt64(bytes, recordOffset + 40)),
                  let offset = safeInt(readUInt64(bytes, recordOffset + 48)),
                  offset <= bytes.count,
                  size <= bytes.count - offset else {
                throw KagiError.invalidInput("Corrupt ZIP64 end-of-central-directory records.")
            }
            return CentralDirectory(entryCount: entryCount, offset: offset, size: size)
        }
        guard legacyOffset <= bytes.count,
              legacySize <= bytes.count - legacyOffset else {
            throw KagiError.invalidInput("Corrupt ZIP central directory bounds.")
        }
        return CentralDirectory(entryCount: legacyCount, offset: legacyOffset, size: legacySize)
    }
    // swiftlint:enable function_body_length

    private struct CentralRecord {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let externalAttributes: UInt32
        let localHeaderOffset: Int
    }

    /// Decodes one central directory record and inflates its payload.
    private static func readEntry(
        in bytes: [UInt8],
        data: Data,
        cursor: inout Int,
        directory: CentralDirectory,
        maximumUncompressedBytes: Int64?
    ) throws -> Entry {
        let record = try readCentralRecord(in: bytes, cursor: &cursor, directory: directory)
        if let maximumUncompressedBytes,
           Int64(record.uncompressedSize) > maximumUncompressedBytes {
            throw KagiError.invalidInput("ZIP bundle exceeds the allowed decompressed size.")
        }
        let rawPayload = try readPayload(for: record, in: bytes, data: data)
        let isDirectory = record.name.hasSuffix("/")
        let posixMode = UInt16((record.externalAttributes >> 16) & 0xFFFF)
        let unpacked = try inflateEntry(
            rawPayload,
            method: Int(record.compressionMethod),
            uncompressedSize: record.uncompressedSize,
            isDirectory: isDirectory,
            compressedSize: record.compressedSize,
            maximumUncompressedBytes: Int64(record.uncompressedSize)
        )
        guard isDirectory ? record.uncompressedSize == 0 : unpacked.count == record.uncompressedSize else {
            throw KagiError.invalidInput("ZIP entry size does not match its declared uncompressed size.")
        }
        return Entry(
            path: record.name,
            data: unpacked,
            posixPermissions: posixMode == 0 ? (isDirectory ? 0o755 : 0o644) : (posixMode & 0o777),
            isDirectory: isDirectory
        )
    }

    // swiftlint:disable:next function_body_length
    private static func readCentralRecord(
        in bytes: [UInt8],
        cursor: inout Int,
        directory: CentralDirectory
    ) throws -> CentralRecord {
        guard cursor + 46 <= directory.end,
              bytes[cursor] == 0x50, bytes[cursor + 1] == 0x4B,
              bytes[cursor + 2] == 0x01, bytes[cursor + 3] == 0x02 else {
            throw KagiError.invalidInput("Corrupt ZIP central directory entry.")
        }
        let compressionMethod = readUInt16(bytes, cursor + 10)
        let rawCompressedSize = readUInt32(bytes, cursor + 20)
        let rawUncompressedSize = readUInt32(bytes, cursor + 24)
        let nameLength = Int(readUInt16(bytes, cursor + 28))
        let extraLength = Int(readUInt16(bytes, cursor + 30))
        let commentLength = Int(readUInt16(bytes, cursor + 32))
        let diskNumber = readUInt16(bytes, cursor + 34)
        let externalAttributes = readUInt32(bytes, cursor + 38)
        let rawLocalHeaderOffset = readUInt32(bytes, cursor + 42)
        let headerEnd = cursor + 46 + nameLength + extraLength + commentLength
        guard headerEnd <= directory.end else {
            throw KagiError.invalidInput("Corrupt ZIP central directory entry length.")
        }
        let nameStart = cursor + 46
        let extraStart = nameStart + nameLength
        let nameBytes = bytes[nameStart..<extraStart]
        guard let name = String(bytes: nameBytes, encoding: .utf8)
            ?? String(bytes: nameBytes, encoding: .isoLatin1) else {
            throw KagiError.invalidInput("Invalid ZIP entry filename.")
        }
        let needsUncompressed = rawUncompressedSize == UInt32.max
        let needsCompressed = rawCompressedSize == UInt32.max
        let needsOffset = rawLocalHeaderOffset == UInt32.max
        let needsDisk = diskNumber == UInt16.max
        var uncompressedSize = UInt64(rawUncompressedSize)
        var compressedSize = UInt64(rawCompressedSize)
        var localHeaderOffset = UInt64(rawLocalHeaderOffset)
        if needsUncompressed || needsCompressed || needsOffset || needsDisk {
            let requirements = ZIP64FieldRequirements(
                uncompressed: needsUncompressed,
                compressed: needsCompressed,
                offset: needsOffset,
                disk: needsDisk
            )
            guard let zip64 = zip64ExtraValues(
                in: bytes,
                start: extraStart,
                length: extraLength,
                requirements: requirements
            ) else {
                throw KagiError.invalidInput("ZIP64 central directory entry is missing its extended values.")
            }
            if needsUncompressed, let value = zip64.uncompressedSize { uncompressedSize = value }
            if needsCompressed, let value = zip64.compressedSize { compressedSize = value }
            if needsOffset, let value = zip64.localHeaderOffset { localHeaderOffset = value }
            if needsDisk, zip64.diskNumber != 0 {
                throw KagiError.invalidInput("Multi-disk ZIP64 archives are not supported.")
            }
        }
        guard diskNumber == 0 || needsDisk,
              let resolvedUncompressedSize = safeInt(uncompressedSize),
              let resolvedCompressedSize = safeInt(compressedSize),
              let resolvedLocalHeaderOffset = safeInt(localHeaderOffset) else {
            throw KagiError.invalidInput("ZIP entry size or offset exceeds this device's address space.")
        }
        cursor = headerEnd
        return CentralRecord(
            name: name,
            compressionMethod: compressionMethod,
            compressedSize: resolvedCompressedSize,
            uncompressedSize: resolvedUncompressedSize,
            externalAttributes: externalAttributes,
            localHeaderOffset: resolvedLocalHeaderOffset
        )
    }

    private struct ZIP64ExtraValues {
        var uncompressedSize: UInt64?
        var compressedSize: UInt64?
        var localHeaderOffset: UInt64?
        var diskNumber: UInt32?
    }

    private struct ZIP64FieldRequirements {
        let uncompressed: Bool
        let compressed: Bool
        let offset: Bool
        let disk: Bool
    }

    private static func zip64ExtraValues(
        in bytes: [UInt8],
        start: Int,
        length: Int,
        requirements: ZIP64FieldRequirements
    ) -> ZIP64ExtraValues? {
        let end = start + length
        var cursor = start
        while cursor + 4 <= end {
            let fieldID = readUInt16(bytes, cursor)
            let fieldLength = Int(readUInt16(bytes, cursor + 2))
            let fieldStart = cursor + 4
            guard fieldStart + fieldLength <= end else { return nil }
            if fieldID == 0x0001 {
                return decodeZIP64Values(
                    in: bytes,
                    start: fieldStart,
                    end: fieldStart + fieldLength,
                    requirements: requirements
                )
            }
            cursor = fieldStart + fieldLength
        }
        return nil
    }

    private static func decodeZIP64Values(
        in bytes: [UInt8],
        start: Int,
        end: Int,
        requirements: ZIP64FieldRequirements
    ) -> ZIP64ExtraValues? {
        var valueOffset = start
        var values = ZIP64ExtraValues()
        if requirements.uncompressed {
            guard valueOffset + 8 <= end else { return nil }
            values.uncompressedSize = readUInt64(bytes, valueOffset)
            valueOffset += 8
        }
        if requirements.compressed {
            guard valueOffset + 8 <= end else { return nil }
            values.compressedSize = readUInt64(bytes, valueOffset)
            valueOffset += 8
        }
        if requirements.offset {
            guard valueOffset + 8 <= end else { return nil }
            values.localHeaderOffset = readUInt64(bytes, valueOffset)
            valueOffset += 8
        }
        if requirements.disk {
            guard valueOffset + 4 <= end else { return nil }
            values.diskNumber = readUInt32(bytes, valueOffset)
        }
        return values
    }

    private static func safeInt(_ value: UInt64) -> Int? {
        guard value <= UInt64(Int.max) else { return nil }
        return Int(value)
    }

    private static func readPayload(for record: CentralRecord, in bytes: [UInt8], data: Data) throws -> Data {
        let localHeaderOffset = record.localHeaderOffset
        guard localHeaderOffset <= bytes.count - 30,
              bytes[localHeaderOffset] == 0x50, bytes[localHeaderOffset + 1] == 0x4B,
              bytes[localHeaderOffset + 2] == 0x03, bytes[localHeaderOffset + 3] == 0x04 else {
            throw KagiError.invalidInput("Corrupt ZIP local file header.")
        }
        let localNameLength = Int(readUInt16(bytes, localHeaderOffset + 26))
        let localExtraLength = Int(readUInt16(bytes, localHeaderOffset + 28))
        let payloadStart = localHeaderOffset + 30 + localNameLength + localExtraLength
        guard payloadStart <= bytes.count,
              record.compressedSize <= bytes.count - payloadStart else {
            throw KagiError.invalidInput("Truncated ZIP entry payload.")
        }
        let payloadEnd = payloadStart + record.compressedSize
        guard payloadEnd <= bytes.count else {
            throw KagiError.invalidInput("Truncated ZIP entry payload.")
        }
        return data.subdata(
            in: data.startIndex.advanced(by: payloadStart)..<data.startIndex.advanced(by: payloadEnd)
        )
    }

    /// Inflates one entry payload according to its declared compression method.
    private static func inflateEntry(
        _ rawPayload: Data,
        method: Int,
        uncompressedSize: Int,
        isDirectory: Bool,
        compressedSize: Int,
        maximumUncompressedBytes: Int64
    ) throws -> Data {
        if isDirectory || compressedSize == 0 { return Data() }
        switch method {
        case 0:
            guard Int64(rawPayload.count) <= maximumUncompressedBytes else {
                throw KagiError.invalidInput("ZIP bundle exceeds the allowed decompressed size.")
            }
            return rawPayload
        case 8:
            return try rawDeflateDecompress(
                rawPayload,
                expectedSize: uncompressedSize,
                maximumOutputBytes: maximumUncompressedBytes
            )
        default:
            throw KagiError.invalidInput("Unsupported ZIP compression method \(method).")
        }
    }

    public static func sanitizeRelativePath(_ rawPath: String) -> String? {
        let unified = rawPath.replacingOccurrences(of: "\\", with: "/")
        guard !unified.hasPrefix("/") else { return nil }
        var parts: [String] = []
        for segment in unified.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." { continue }
            if segment == ".." { return nil }
            parts.append(String(segment))
        }
        return parts.joined(separator: "/")
    }

    private static func rawDeflateDecompress(
        _ compressed: Data,
        expectedSize: Int,
        maximumOutputBytes: Int64
    ) throws -> Data {
        if compressed.isEmpty { return Data() }
        guard maximumOutputBytes >= 0,
              Int64(expectedSize) <= maximumOutputBytes,
              let maximumCapacity = Int(exactly: maximumOutputBytes + 1) else {
            throw KagiError.invalidInput("ZIP bundle exceeds the allowed decompressed size.")
        }
        let initialCapacity = min(max(expectedSize, compressed.count * 4, 4096), maximumCapacity)
        var capacity = max(1, initialCapacity)
        while capacity <= maximumCapacity {
            var destination = Data(count: capacity)
            let decodedCount: Int = destination.withUnsafeMutableBytes { dstBuf in
                compressed.withUnsafeBytes { srcBuf in
                    guard let dstBase = dstBuf.bindMemory(to: UInt8.self).baseAddress,
                          let srcBase = srcBuf.bindMemory(to: UInt8.self).baseAddress else {
                        return 0
                    }
                    return kagi_compression_decode_buffer(
                        dstBase,
                        capacity,
                        srcBase,
                        compressed.count,
                        KAGI_COMPRESSION_ZLIB
                    )
                }
            }
            if Int64(decodedCount) > maximumOutputBytes {
                throw KagiError.invalidInput("ZIP bundle exceeds the allowed decompressed size.")
            }
            if decodedCount > 0 && (decodedCount < capacity || decodedCount == expectedSize) {
                destination.count = decodedCount
                return destination
            }
            if capacity == maximumCapacity { break }
            capacity = min(capacity * 2, maximumCapacity)
        }
        throw KagiError.invalidInput("Failed to inflate compressed ZIP entry.")
    }

    private static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(readUInt16(bytes, offset)) | (UInt32(readUInt16(bytes, offset + 2)) << 16)
    }

    private static func readUInt64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        UInt64(readUInt32(bytes, offset)) | (UInt64(readUInt32(bytes, offset + 4)) << 32)
    }
}

// MARK: - File-backed streaming extraction

extension ZipArchiveService {
    static func extractArchiveStreaming(
        at archiveURL: URL,
        to destinationDirectory: URL,
        maximumUncompressedBytes: Int64,
        fileManager: FileManager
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
        guard directory.entryCount <= Self.maximumArchiveEntryCount,
              directory.entryCount <= directory.size / 46 else {
            throw KagiError.invalidInput("ZIP central directory has an invalid entry count.")
        }
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let resolvedRoot = destinationDirectory.standardizedFileURL.path
        var cursor = directory.offset
        var totalUncompressedBytes: Int64 = 0

        for _ in 0..<directory.entryCount {
            let record = try readCentralRecord(
                from: input,
                cursor: &cursor,
                directory: directory,
                fileSize: fileSize
            )
            let declaredSize = Int64(record.uncompressedSize)
            guard declaredSize <= maximumUncompressedBytes - totalUncompressedBytes else {
                throw KagiError.invalidInput("ZIP bundle exceeds the allowed decompressed size.")
            }
            totalUncompressedBytes += declaredSize

            guard let relativePath = sanitizeRelativePath(record.name), !relativePath.isEmpty else { continue }
            let targetURL = destinationDirectory.appendingPathComponent(relativePath).standardizedFileURL
            guard targetURL.path == resolvedRoot || targetURL.path.hasPrefix(resolvedRoot + "/") else {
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
                try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            try fileManager.createDirectory(
                at: targetURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            guard fileManager.createFile(atPath: targetURL.path, contents: nil) else {
                throw KagiError.storage("Unable to create extracted archive file.")
            }
            let output = try FileHandle(forWritingTo: targetURL)
            defer { try? output.close() }
            let payloadOffset = try localPayloadOffset(for: record, in: input, fileSize: fileSize)
            let actualSize: Int64
            switch record.compressionMethod {
            case 0:
                guard record.compressedSize == record.uncompressedSize else {
                    throw KagiError.invalidInput("Stored ZIP entry has inconsistent size metadata.")
                }
                actualSize = try copyFileRegion(
                    from: input,
                    offset: payloadOffset,
                    length: record.compressedSize,
                    to: output
                )
            case 8:
                var decoded: UInt64 = 0
                let status = kagi_compression_decode_fd_region(
                    Int32(input.fileDescriptor),
                    payloadOffset,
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
                actualSize = Int64(decoded)
            default:
                throw KagiError.invalidInput("Unsupported ZIP compression method \(record.compressionMethod).")
            }
            guard actualSize == declaredSize else {
                throw KagiError.invalidInput("ZIP entry size does not match its declared uncompressed size.")
            }
            let permissions = posixMode == 0 ? 0o644 : Int(posixMode & 0o777)
            try? fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: targetURL.path)
        }
        guard cursor <= directory.end else {
            throw KagiError.invalidInput("ZIP central directory bounds are invalid.")
        }
    }

    private static func streamingCentralDirectory(
        in input: FileHandle,
        fileSize: UInt64
    ) throws -> CentralDirectory {
        let tailSize = Int(min(fileSize, 65_557))
        let tailOffset = fileSize - UInt64(tailSize)
        let tail = try readFileRange(input, offset: tailOffset, count: tailSize)
        let bytes = [UInt8](tail)
        var eocdIndex: Int?
        if bytes.count >= 22 {
            for index in stride(from: bytes.count - 22, through: 0, by: -1) {
                if bytes[index] == 0x50, bytes[index + 1] == 0x4B,
                   bytes[index + 2] == 0x05, bytes[index + 3] == 0x06 {
                    eocdIndex = index
                    break
                }
            }
        }
        guard let eocdIndex else {
            throw KagiError.invalidInput("Missing ZIP End of Central Directory record.")
        }
        let eocdOffset = tailOffset + UInt64(eocdIndex)
        let legacyCount = Int(readUInt16(bytes, eocdIndex + 10))
        let legacySize = UInt64(readUInt32(bytes, eocdIndex + 12))
        let legacyOffset = UInt64(readUInt32(bytes, eocdIndex + 16))
        let locatorOffset = eocdOffset >= 20 ? eocdOffset - 20 : UInt64.max
        let hasLocator: Bool
        let locator: [UInt8]
        if locatorOffset != UInt64.max {
            locator = [UInt8](try readFileRange(input, offset: locatorOffset, count: 20))
            hasLocator = readUInt32(locator, 0) == 0x07064B50
        } else {
            locator = []
            hasLocator = false
        }
        let needsZIP64 = legacyCount == Int(UInt16.max)
            || legacySize == UInt64(UInt32.max)
            || legacyOffset == UInt64(UInt32.max)

        let result: CentralDirectory
        if hasLocator || needsZIP64 {
            guard hasLocator,
                  readUInt32(locator, 4) == 0,
                  readUInt32(locator, 16) == 1 else {
                throw KagiError.invalidInput("Corrupt ZIP64 locator.")
            }
            let recordOffset = readUInt64(locator, 8)
            guard recordOffset <= fileSize, fileSize - recordOffset >= 56,
                  locatorOffset >= recordOffset + 56 else {
                throw KagiError.invalidInput("Corrupt ZIP64 end-of-central-directory bounds.")
            }
            let zip64 = [UInt8](try readFileRange(input, offset: recordOffset, count: 56))
            guard readUInt32(zip64, 0) == 0x06064B50,
                  readUInt64(zip64, 4) >= 44,
                  readUInt32(zip64, 16) == 0,
                  readUInt32(zip64, 20) == 0 else {
                throw KagiError.invalidInput("Corrupt ZIP64 end-of-central-directory record.")
            }
            let entriesOnDisk = readUInt64(zip64, 24)
            let entryCount = readUInt64(zip64, 32)
            let size = readUInt64(zip64, 40)
            let offset = readUInt64(zip64, 48)
            guard entriesOnDisk == entryCount,
                  entryCount <= UInt64(Int.max),
                  size <= UInt64(Int.max),
                  offset <= fileSize,
                  size <= fileSize - offset else {
                throw KagiError.invalidInput("ZIP64 central directory bounds are invalid.")
            }
            result = CentralDirectory(entryCount: Int(entryCount), offset: Int(offset), size: Int(size))
        } else {
            guard legacyOffset <= fileSize,
                  legacySize <= fileSize - legacyOffset else {
                throw KagiError.invalidInput("Corrupt ZIP central directory bounds.")
            }
            result = CentralDirectory(entryCount: legacyCount, offset: Int(legacyOffset), size: Int(legacySize))
        }
        guard result.entryCount >= 0, result.entryCount <= result.size / 46 else {
            throw KagiError.invalidInput("ZIP central directory is too small for its declared entries.")
        }
        return result
    }

    private static func readCentralRecord(
        from input: FileHandle,
        cursor: inout Int,
        directory: CentralDirectory,
        fileSize: UInt64
    ) throws -> CentralRecord {
        guard cursor >= 0, cursor <= directory.end - 46 else {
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
        guard recordSize <= directory.end - cursor else {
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
        try file.seek(toOffset: offset)
        let data = try file.read(upToCount: count) ?? Data()
        guard data.count == count else {
            throw KagiError.invalidInput("Unexpected end of ZIP archive.")
        }
        return data
    }
}
