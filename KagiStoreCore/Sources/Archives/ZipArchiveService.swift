// Copyright (c) KagiStore. All rights reserved.

import Compression
import Foundation
import KagiStoreDomain

/// Pure-Swift ZIP archive reader and writer used to unpack and repack `.ipa` bundles without external dependencies.
public enum ZipArchiveService {
    public struct Entry: Sendable, Equatable {
        public var path: String
        public var data: Data
        public var posixPermissions: UInt16
        public var isDirectory: Bool

        public init(path: String, data: Data, posixPermissions: UInt16 = 0o644, isDirectory: Bool = false) {
            self.path = path
            self.data = data
            self.posixPermissions = posixPermissions
            self.isDirectory = isDirectory
        }
    }

    public static func extractArchive(at archiveURL: URL,
                                      to destinationDirectory: URL,
                                      fileManager: FileManager = .default) throws {
        let data = try Data(contentsOf: archiveURL)
        try extractArchive(data: data, to: destinationDirectory, fileManager: fileManager)
    }

    public static func extractArchive(data: Data,
                                      to destinationDirectory: URL,
                                      fileManager: FileManager = .default) throws {
        let entries = try readEntries(from: data)
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let resolvedRoot = destinationDirectory.standardizedFileURL.path

        for entry in entries {
            guard let safeRelative = sanitizeRelativePath(entry.path), !safeRelative.isEmpty else {
                continue
            }
            let targetURL = destinationDirectory.appendingPathComponent(safeRelative).standardizedFileURL
            guard targetURL.path == resolvedRoot || targetURL.path.hasPrefix(resolvedRoot + "/") else {
                throw KagiError.invalidInput("Archive contains an unsafe path: \(entry.path)")
            }

            if entry.isDirectory {
                try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
            } else {
                try fileManager.createDirectory(at: targetURL.deletingLastPathComponent(),
                                                                                        withIntermediateDirectories: true)
                try entry.data.write(to: targetURL, options: .atomic)
                let perms = entry.posixPermissions != 0 ? Int(entry.posixPermissions) : 0o644
                try? fileManager.setAttributes([.posixPermissions: perms], ofItemAtPath: targetURL.path)
            }
        }
    }

    public static func createArchive(from sourceDirectory: URL,
                                     to destinationArchiveURL: URL,
                                     fileManager: FileManager = .default) throws {
        var entries: [Entry] = []
        let baseURL = sourceDirectory.standardizedFileURL
        guard let enumerator = fileManager.enumerator(
            at: baseURL,
            includingPropertiesForKeys: [.isDirectoryKey, .posixPermissionsKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw KagiError.storage("Unable to enumerate staged archive directory.")
        }

        for case let fileURL as URL in enumerator {
            let standardized = fileURL.standardizedFileURL
            guard standardized.path.hasPrefix(baseURL.path + "/") else { continue }
            let relativePath = String(standardized.path.dropFirst(baseURL.path.count + 1))
            guard !relativePath.isEmpty else { continue }

            let values = try? standardized.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                continue
            }
            let attrs = try? fileManager.attributesOfItem(atPath: standardized.path)
            let posix = (attrs?[.posixPermissions] as? NSNumber)?
                         .uint16Value ?
                         ?
                         (values?.isDirectory == true ? 0o755 : 0o644)

            if values?.isDirectory == true {
                entries.append(Entry(path: relativePath + "/",
                                     data: Data(),
                                     posixPermissions: posix,
                                     isDirectory: true))
            } else {
                let fileData = try Data(contentsOf: standardized)
                entries.append(Entry(path: relativePath, data: fileData, posixPermissions: posix, isDirectory: false))
            }
        }

        let archiveData = try writeEntries(entries)
        try fileManager.createDirectory(at: destinationArchiveURL.deletingLastPathComponent(),
                                                                                            withIntermediateDirectories: true)
        try archiveData.write(to: destinationArchiveURL, options: .atomic)
    }

    public static func readEntries(from data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        let directory = try centralDirectory(in: bytes)
        var entries: [Entry] = []
        entries.reserveCapacity(directory.entryCount)

        var cursor = directory.offset
        for _ in 0..<directory.entryCount {
            let entry = try readEntry(
                in: bytes,
                data: data,
                cursor: &cursor,
                directory: directory
            )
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

    /// Decodes one central directory record and inflates its payload.
    private static func readEntry(
        in bytes: [UInt8],
        data: Data,
        cursor: inout Int,
        directory: CentralDirectory
    ) throws -> Entry {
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
        let externalAttrs = readUInt32(bytes, cursor + 38)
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

        guard localHeaderOffset + 30 <= bytes.count,
              bytes[localHeaderOffset] == 0x50, bytes[localHeaderOffset + 1] == 0x4B,
              bytes[localHeaderOffset + 2] == 0x03, bytes[localHeaderOffset + 3] == 0x04 else {
            throw KagiError.invalidInput("Corrupt ZIP local file header.")
        }
        let localNameLen = Int(readUInt16(bytes, localHeaderOffset + 26))
        let localExtraLen = Int(readUInt16(bytes, localHeaderOffset + 28))
        let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
        let payloadEnd = payloadStart + compressedSize
        guard payloadEnd <= bytes.count else {
            throw KagiError.invalidInput("Truncated ZIP entry payload.")
        }

        let isDirectory = name.hasSuffix("/")
        let posixMode = UInt16((externalAttrs >> 16) & 0xFFFF)
        let rawPayload = data.subdata(
            in: data.startIndex.advanced(by: payloadStart)..<data.startIndex.advanced(by: payloadEnd)
        )
        let unpacked = try inflateEntry(
            rawPayload,
            method: Int(compressionMethod),
            uncompressedSize: uncompressedSize,
            isDirectory: isDirectory,
            compressedSize: compressedSize
        )
        return Entry(
            path: name,
            data: unpacked,
            posixPermissions: posixMode == 0 ? (isDirectory ? 0o755 : 0o644) : (posixMode & 0o777),
            isDirectory: isDirectory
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

    public static func writeEntries(_ entries: [Entry]) throws -> Data {
        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameBytes = Data(entry.path.utf8)
            let localHeaderOffset = UInt32(archive.count)
            let crc = crc32(entry.data)

            let method: UInt16
            let storedPayload: Data
            if entry.isDirectory || entry.data.isEmpty {
                method = 0
                storedPayload = Data()
            } else if let deflated = rawDeflateCompress(entry.data), deflated.count < entry.data.count {
                method = 8
                storedPayload = deflated
            } else {
                method = 0
                storedPayload = entry.data
            }

            // Local file header
            appendUInt32(&archive, 0x04034B50)
            appendUInt16(&archive, 20)
            appendUInt16(&archive, 0x0800) // UTF-8 filename flag
            appendUInt16(&archive, method)
            appendUInt16(&archive, 0)
            appendUInt16(&archive, 0)
            appendUInt32(&archive, crc)
            appendUInt32(&archive, UInt32(storedPayload.count))
            appendUInt32(&archive, UInt32(entry.data.count))
            appendUInt16(&archive, UInt16(nameBytes.count))
            appendUInt16(&archive, 0)
            archive.append(nameBytes)
            archive.append(storedPayload)

            // Central directory header
            let modeType: UInt32 = entry.isDirectory ? 0o040000 : 0o100000
            let unixPerms: UInt32 = UInt32(entry.posixPermissions == 0 ?
                                           (entry.isDirectory ? 0o755 : 0o644) : entry.posixPermissions)
            let externalAttrs: UInt32 = ((modeType | unixPerms) << 16) | (entry.isDirectory ? 0x10 : 0x00)

            appendUInt32(&centralDirectory, 0x02014B50)
            appendUInt16(&centralDirectory, 0x0314) // Unix + version 2.0
            appendUInt16(&centralDirectory, 20)
            appendUInt16(&centralDirectory, 0x0800)
            appendUInt16(&centralDirectory, method)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt32(&centralDirectory, crc)
            appendUInt32(&centralDirectory, UInt32(storedPayload.count))
            appendUInt32(&centralDirectory, UInt32(entry.data.count))
            appendUInt16(&centralDirectory, UInt16(nameBytes.count))
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt32(&centralDirectory, externalAttrs)
            appendUInt32(&centralDirectory, localHeaderOffset)
            centralDirectory.append(nameBytes)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        // End of central directory
        appendUInt32(&archive, 0x06054B50)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, UInt16(entries.count))
        appendUInt16(&archive, UInt16(entries.count))
        appendUInt32(&archive, cdSize)
        appendUInt32(&archive, cdOffset)
        appendUInt16(&archive, 0)

        return archive
    }

    // MARK: - Compression & Checksum Helpers

    public static func sanitizeRelativePath(_ rawPath: String) -> String? {
        let unified = rawPath.replacingOccurrences(of: "\\", with: "/")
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
                    return compression_decode_buffer(
                        dstBase,
                        capacity,
                        srcBase,
                        compressed.count,
                        nil,
                        COMPRESSION_ZLIB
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

    private static func rawDeflateCompress(_ source: Data) -> Data? {
        guard !source.isEmpty else { return Data() }
        let capacity = source.count + max(512, source.count / 8)
        var destination = Data(count: capacity)
        let encodedCount: Int = destination.withUnsafeMutableBytes { dstBuf in
            source.withUnsafeBytes { srcBuf in
                guard let dstBase = dstBuf.bindMemory(to: UInt8.self).baseAddress,
                      let srcBase = srcBuf.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_encode_buffer(
                    dstBase,
                    capacity,
                    srcBase,
                    source.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard encodedCount > 0 else { return nil }
        destination.count = encodedCount
        return destination
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            var entry = (crc ^ UInt32(byte)) & 0xFF
            for _ in 0..<8 {
                entry = (entry & 1) != 0 ? (0xEDB88320 ^ (entry >> 1)) : (entry >> 1)
            }
            crc = (crc >> 8) ^ entry
        }
        return ~crc
    }

    private static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(readUInt16(bytes, offset)) | (UInt32(readUInt16(bytes, offset + 2)) << 16)
    }

    private static func appendUInt16(_ data: inout Data, _ value: UInt16) {
        let le = value.littleEndian
        withUnsafeBytes(of: le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        let le = value.littleEndian
        withUnsafeBytes(of: le) { data.append(contentsOf: $0) }
    }
}
