// Copyright (c) KagiStore. All rights reserved.

import CCompression
import Foundation
import KagiFoundation

extension ZipArchiveService {
    public static func readEntries(from data: Data) throws -> [Entry] {
        try readEntries(from: data, maximumUncompressedBytes: nil)
    }

    /// Reads archive entries while enforcing an aggregate decompressed-size ceiling when supplied.
    public static func readEntries(
        from data: Data,
        maximumUncompressedBytes: Int64?
    ) throws -> [Entry] {
        if let maximumUncompressedBytes, maximumUncompressedBytes < 0 {
            throw KagiError.invalidInput("ZIP decompressed size limit cannot be negative.")
        }
        let bytes = [UInt8](data)
        let directory = try centralDirectory(in: bytes)
        var entries: [Entry] = []
        entries.reserveCapacity(directory.entryCount)

        var cursor = directory.offset
        var totalUncompressedBytes: Int64 = 0
        for _ in 0..<directory.entryCount {
            let remaining = maximumUncompressedBytes.map { max(0, $0 - totalUncompressedBytes) }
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

    /// Scans backwards for the End of Central Directory signature and decodes its bounds.
    static func centralDirectory(in bytes: [UInt8]) throws -> CentralDirectory {
        guard bytes.count >= 22 else {
            throw KagiError.invalidInput("Archive is too small to be a valid ZIP/IPA file.")
        }
        let minOffset = max(0, bytes.count - 65_557)
        var eocdOffset: Int?
        for idx in stride(from: bytes.count - 22, through: minOffset, by: -1) {
            if bytes[idx] == 0x50, bytes[idx + 1] == 0x4B,
               bytes[idx + 2] == 0x05, bytes[idx + 3] == 0x06 {
                eocdOffset = idx
                break
            }
        }
        guard let eocdOffset else {
            throw KagiError.invalidInput("Missing ZIP End of Central Directory record.")
        }
        let entryCount = Int(readUInt16(bytes, eocdOffset + 10))
        let size = Int(readUInt32(bytes, eocdOffset + 12))
        let offset = Int(readUInt32(bytes, eocdOffset + 16))
        guard offset >= 0, size >= 0, offset + size <= bytes.count else {
            throw KagiError.invalidInput("Corrupt ZIP central directory bounds.")
        }
        return CentralDirectory(entryCount: entryCount, offset: offset, size: size)
    }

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
            compressedSize: record.compressedSize
        )
        return Entry(
            path: record.name,
            data: unpacked,
            posixPermissions: posixMode == 0 ? (isDirectory ? 0o755 : 0o644) : (posixMode & 0o777),
            isDirectory: isDirectory
        )
    }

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
        let compressedSize = Int(readUInt32(bytes, cursor + 20))
        let uncompressedSize = Int(readUInt32(bytes, cursor + 24))
        let nameLength = Int(readUInt16(bytes, cursor + 28))
        let extraLength = Int(readUInt16(bytes, cursor + 30))
        let commentLength = Int(readUInt16(bytes, cursor + 32))
        let externalAttributes = readUInt32(bytes, cursor + 38)
        let localHeaderOffset = Int(readUInt32(bytes, cursor + 42))
        let headerEnd = cursor + 46 + nameLength + extraLength + commentLength
        guard headerEnd <= directory.end else {
            throw KagiError.invalidInput("Corrupt ZIP central directory entry length.")
        }
        let nameBytes = bytes[(cursor + 46)..<(cursor + 46 + nameLength)]
        guard let name = String(bytes: nameBytes, encoding: .utf8)
            ?? String(bytes: nameBytes, encoding: .isoLatin1) else {
            throw KagiError.invalidInput("Invalid ZIP entry filename.")
        }
        cursor = headerEnd
        return CentralRecord(
            name: name,
            compressionMethod: compressionMethod,
            compressedSize: compressedSize,
            uncompressedSize: uncompressedSize,
            externalAttributes: externalAttributes,
            localHeaderOffset: localHeaderOffset
        )
    }

    private static func readPayload(for record: CentralRecord, in bytes: [UInt8], data: Data) throws -> Data {
        let localHeaderOffset = record.localHeaderOffset
        guard localHeaderOffset + 30 <= bytes.count,
              bytes[localHeaderOffset] == 0x50, bytes[localHeaderOffset + 1] == 0x4B,
              bytes[localHeaderOffset + 2] == 0x03, bytes[localHeaderOffset + 3] == 0x04 else {
            throw KagiError.invalidInput("Corrupt ZIP local file header.")
        }
        let localNameLength = Int(readUInt16(bytes, localHeaderOffset + 26))
        let localExtraLength = Int(readUInt16(bytes, localHeaderOffset + 28))
        let payloadStart = localHeaderOffset + 30 + localNameLength + localExtraLength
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
        compressedSize: Int
    ) throws -> Data {
        if isDirectory || compressedSize == 0 { return Data() }
        switch method {
        case 0:
            return rawPayload
        case 8:
            return try rawDeflateDecompress(rawPayload, expectedSize: uncompressedSize)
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

    private static func rawDeflateDecompress(_ compressed: Data, expectedSize: Int) throws -> Data {
        if compressed.isEmpty { return Data() }
        let initialCapacity = max(expectedSize, compressed.count * 4, 4096)
        var capacity = initialCapacity
        while capacity <= max(initialCapacity * 16, 64 * 1024 * 1024) {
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
            if decodedCount > 0 && (decodedCount < capacity || decodedCount == expectedSize) {
                destination.count = decodedCount
                return destination
            }
            capacity *= 2
        }
        throw KagiError.invalidInput("Failed to inflate compressed ZIP entry.")
    }

    private static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(readUInt16(bytes, offset)) | (UInt32(readUInt16(bytes, offset + 2)) << 16)
    }
}
