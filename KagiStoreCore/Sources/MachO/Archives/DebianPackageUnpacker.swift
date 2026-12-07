// Copyright (c) KagiStore. All rights reserved.

import Archives
import CZstd
import Compression
import Foundation
import KagiStoreDomain
import Storage

/// Unpacks Debian `.deb` archives (`ar` + `tar` compressed with gzip, xz/lzma, zstd, or uncompressed).
public enum DebianPackageUnpacker {
    public struct UnpackedDeb: Sendable {
        public var controlFields: [String: String]
        public var rootDirectory: URL

        public init(controlFields: [String: String], rootDirectory: URL) {
            self.controlFields = controlFields
            self.rootDirectory = rootDirectory
        }
    }

    /// Extracts a `.deb` archive into `destinationDirectory` and parses Debian control metadata when present.
    public static func unpack(
        debURL: URL,
        to destinationDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> UnpackedDeb {
        let data = try Data(contentsOf: debURL)
        return try unpack(debData: data, to: destinationDirectory, fileManager: fileManager)
    }

    /// Extracts raw `.deb` bytes into `destinationDirectory`.
    public static func unpack(
        debData: Data,
        to destinationDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> UnpackedDeb {
        let members = try parseArMembers(debData)
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        var controlFields: [String: String] = [:]
        var foundDataTar = false

        for member in members {
            let cleanName = member.name.hasSuffix("/") ? String(member.name.dropLast()) : member.name
            if cleanName.hasPrefix("control.tar") {
                if let tarData = try? decompressMember(named: cleanName, payload: member.payload) {
                    let controlDir = destinationDirectory.appendingPathComponent("_control", isDirectory: true)
                    try? extractTar(data: tarData, to: controlDir, fileManager: fileManager)
                    let controlFile = controlDir.appendingPathComponent("control")
                    if let text = try? String(contentsOf: controlFile, encoding: .utf8) {
                        controlFields = parseControlText(text)
                    }
                    try? fileManager.removeItem(at: controlDir)
                }
            } else if cleanName.hasPrefix("data.tar") {
                let tarData = try decompressMember(named: cleanName, payload: member.payload)
                try extractTar(data: tarData, to: destinationDirectory, fileManager: fileManager)
                foundDataTar = true
            }
        }

        guard foundDataTar else {
            throw KagiError.invalidInput("Debian package is missing a data.tar payload.")
        }

        return UnpackedDeb(controlFields: controlFields, rootDirectory: destinationDirectory)
    }

    // MARK: - AR Parser

    public struct ArMember: Sendable {
        public var name: String
        public var payload: Data
    }

    public static func parseArMembers(_ data: Data) throws -> [ArMember] {
        let bytes = [UInt8](data)
        let signature = Array("!<arch>\n".utf8)
        guard bytes.starts(with: signature) else {
            throw KagiError.invalidInput("File does not start with Debian ar archive signature.")
        }

        var cursor = signature.count
        var members: [ArMember] = []

        while cursor < bytes.count {
            if cursor + 1 == bytes.count && bytes[cursor] == 0x0A {
                break
            }
            guard cursor + 60 <= bytes.count,
                  bytes[cursor + 58] == 0x60,
                  bytes[cursor + 59] == 0x0A else {
                throw KagiError.invalidInput("Malformed Debian ar member header.")
            }

            guard let rawName = String(bytes: bytes[cursor..<(cursor + 16)], encoding: .ascii),
                  let rawSize = String(bytes: bytes[(cursor + 48)..<(cursor + 58)], encoding: .ascii),
                  let memberSize = Int(rawSize.trimmingCharacters(in: .whitespaces)),
                  memberSize >= 0,
                  cursor + 60 + memberSize <= bytes.count else {
                throw KagiError.invalidInput("Invalid Debian ar member size.")
            }

            var memberName = rawName.trimmingCharacters(in: .whitespaces)
            var payloadStart = cursor + 60
            var payloadLength = memberSize

            // BSD extended filename (#1/<len>)
            if memberName.hasPrefix("#1/"),
               let extLen = Int(memberName.dropFirst(3)),
               extLen >= 0,
               extLen <= payloadLength {
                let nameSlice = bytes[payloadStart..<(payloadStart + extLen)]
                let trimmedNameBytes = nameSlice.prefix { $0 != 0 }
                if let decoded = String(bytes: trimmedNameBytes, encoding: .utf8) {
                    memberName = decoded
                }
                payloadStart += extLen
                payloadLength -= extLen
            }

            let payload =
                data.subdata(in: data.startIndex.advanced(by: payloadStart)..<data.startIndex.advanced(by: payloadStart + payloadLength))
            members.append(ArMember(name: memberName, payload: payload))

            cursor += 60 + memberSize
            if memberSize % 2 != 0 && cursor < bytes.count {
                cursor += 1
            }
        }

        return members
    }

    // MARK: - Decompression (tar, gz, xz, lzma, zst)

    public static func decompressMember(named name: String, payload: Data) throws -> Data {
        let lower = name.lowercased()
        if lower.hasSuffix(".tar") {
            return payload
        }
        let isGzipMagic = payload.count >= 2
            && payload[payload.startIndex] == 0x1F
            && payload[payload.startIndex.advanced(by: 1)] == 0x8B
        if lower.hasSuffix(".gz") || isGzipMagic {
            return try decompressGzip(payload)
        }
        if lower.hasSuffix(".zst") || lower.hasSuffix(".zstd") || isZstdMagic(payload) {
            return try decompressZstd(payload)
        }
        if lower.hasSuffix(".xz") || lower.hasSuffix(".lzma") {
            return try decompressLZMA(payload)
        }
        return payload
    }

    private static func isZstdMagic(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        return [UInt8](data.prefix(4)) == [0x28, 0xB5, 0x2F, 0xFD]
    }

    private static func decompressGzip(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 0x08 else {
            throw KagiError.invalidInput("Invalid gzip header in Debian archive.")
        }
        let flags = bytes[3]
        var idx = 10
        if (flags & 0x04) != 0 {
            guard idx + 2 <= bytes.count else { throw KagiError.invalidInput("Truncated gzip extra field.") }
            let xlen = Int(bytes[idx]) | (Int(bytes[idx + 1]) << 8)
            idx += 2 + xlen
        }
        if (flags & 0x08) != 0 {
            while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
            idx += 1
        }
        if (flags & 0x10) != 0 {
            while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
            idx += 1
        }
        if (flags & 0x02) != 0 {
            idx += 2
        }
        guard idx <= bytes.count - 8 else {
            throw KagiError.invalidInput("Truncated gzip body.")
        }
        let rawDeflate = Data(bytes[idx..<(bytes.count - 8)])
        return try decodeWithCompression(rawDeflate, algorithm: COMPRESSION_ZLIB)
    }

    private static func decompressLZMA(_ data: Data) throws -> Data {
        try decodeWithCompression(data, algorithm: COMPRESSION_LZMA)
    }

    private static func decompressZstd(_ data: Data) throws -> Data {
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen = 0
        let rc = data.withUnsafeBytes { rawBuf -> Int32 in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return kagi_zstd_decompress(base, data.count, &outPtr, &outLen)
        }
        guard rc == 0, let ptr = outPtr else {
            throw KagiError.invalidInput("Failed to decompress Zstandard Debian payload.")
        }
        defer { free(ptr) }
        return Data(bytes: ptr, count: outLen)
    }

    private static func decodeWithCompression(_ source: Data, algorithm: compression_algorithm) throws -> Data {
        if source.isEmpty { return Data() }
        var capacity = max(source.count * 6, 16_384)
        let maxCapacity = 256 * 1024 * 1024
        while capacity <= maxCapacity {
            var destination = Data(count: capacity)
            let decoded: Int = destination.withUnsafeMutableBytes { dst in
                source.withUnsafeBytes { src in
                    guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress,
                          let srcBase = src.bindMemory(to: UInt8.self).baseAddress else {
                        return 0
                    }
                    return compression_decode_buffer(dstBase, capacity, srcBase, source.count, nil, algorithm)
                }
            }
            if decoded > 0 && decoded < capacity {
                destination.count = decoded
                return destination
            }
            capacity *= 2
        }
        throw KagiError.invalidInput("Compressed Debian stream exceeded decompression bounds.")
    }

    // MARK: - Safe POSIX / PAX / GNU Tar Extractor

    public static func extractTar(
        data: Data,
        to destinationDirectory: URL,
        fileManager: FileManager = .default
    ) throws {
        let bytes = [UInt8](data)
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let rootPath = destinationDirectory.standardizedFileURL.path

        var cursor = 0
        var pendingLongName: String?
        var pendingPaxPath: String?

        while cursor + 512 <= bytes.count {
            let header = Array(bytes[cursor..<(cursor + 512)])
            if header.allSatisfy({ $0 == 0 }) {
                break
            }

            let namePart = readNullTerminatedString(header, offset: 0, length: 100)
            let prefixPart = readNullTerminatedString(header, offset: 345, length: 155)
            let sizeValue = parseTarSize(header, offset: 124, length: 12)
            let modeValue = parseTarOctal(header, offset: 100, length: 8)
            let typeFlag = header[156]

            let dataStart = cursor + 512
            let dataEnd = dataStart + sizeValue
            guard sizeValue >= 0, dataEnd <= bytes.count else {
                throw KagiError.invalidInput("Truncated tar entry inside Debian archive.")
            }

            let alignedBlocks = (sizeValue + 511) / 512
            cursor = dataStart + alignedBlocks * 512

            // GNU LongLink ('L' = 0x4C)
            if typeFlag == 0x4C {
                let raw = bytes[dataStart..<dataEnd].prefix { $0 != 0 }
                pendingLongName = String(bytes: raw, encoding: .utf8)
                continue
            }

            // PAX extended header ('x' = 0x78)
            if typeFlag == 0x78 {
                if let text = String(bytes: bytes[dataStart..<dataEnd], encoding: .utf8) {
                    pendingPaxPath = parsePaxPath(text)
                }
                continue
            }

            // Global PAX header ('g' = 0x67)
            if typeFlag == 0x67 {
                continue
            }

            let combinedName: String
            if let pax = pendingPaxPath {
                combinedName = pax
            } else if let long = pendingLongName {
                combinedName = long
            } else if !prefixPart.isEmpty {
                combinedName = "\(prefixPart)/\(namePart)"
            } else {
                combinedName = namePart
            }
            pendingLongName = nil
            pendingPaxPath = nil

            guard let safeRelative = ZipArchiveService.sanitizeRelativePath(combinedName),
                  !safeRelative.isEmpty else {
                continue
            }

            let outputURL = destinationDirectory.appendingPathComponent(safeRelative).standardizedFileURL
            guard outputURL.path == rootPath || outputURL.path.hasPrefix(rootPath + "/") else {
                throw KagiError.invalidInput("Tar entry attempted path traversal: \(combinedName)")
            }

            // Directory ('5' = 0x35)
            if typeFlag == 0x35 || combinedName.hasSuffix("/") {
                try fileManager.createDirectory(at: outputURL, withIntermediateDirectories: true)
                continue
            }

            // Regular file ('0' = 0x30 or NUL = 0x00)
            if typeFlag == 0x30 || typeFlag == 0x00 {
                try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(),
                                                                                        withIntermediateDirectories: true)
                let entryData =
                    data.subdata(in: data.startIndex.advanced(by: dataStart)..<data.startIndex.advanced(by: dataEnd))
                try entryData.write(to: outputURL, options: .atomic)
                let perms = modeValue == 0 ? 0o644 : (modeValue & 0o777)
                try? fileManager.setAttributes([.posixPermissions: perms], ofItemAtPath: outputURL.path)
            }
        }
    }

    public static func parseControlText(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var lastKey: String?
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix(" ") || line.hasPrefix("\t"), let key = lastKey {
                let existing = result[key] ?? ""
                result[key] = existing + "\n" + line.trimmingCharacters(in: .whitespaces)
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                result[key] = value
                lastKey = key
            }
        }
        return result
    }

    private static func readNullTerminatedString(_ bytes: [UInt8], offset: Int, length: Int) -> String {
        let slice = bytes[offset..<(offset + length)].prefix { $0 != 0 }
        return String(bytes: slice, encoding: .utf8) ?? ""
    }

    private static func parseTarOctal(_ bytes: [UInt8], offset: Int, length: Int) -> Int {
        let str = readNullTerminatedString(bytes, offset: offset, length: length)
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\0")))
        return Int(str, radix: 8) ?? 0
    }

    private static func parseTarSize(_ bytes: [UInt8], offset: Int, length: Int) -> Int {
        // GNU base-256 size encoding when high bit is set
        if (bytes[offset] & 0x80) != 0 {
            var value = 0
            for idx in (offset + 1)..<(offset + length) {
                value = (value << 8) | Int(bytes[idx])
            }
            return value
        }
        return parseTarOctal(bytes, offset: offset, length: length)
    }

    private static func parsePaxPath(_ paxContent: String) -> String? {
        for line in paxContent.split(separator: "\n") {
            guard let space = line.firstIndex(of: " ") else { continue }
            let kv = line[line.index(after: space)...]
            if kv.hasPrefix("path=") {
                return String(kv.dropFirst(5))
            }
        }
        return nil
    }
}
