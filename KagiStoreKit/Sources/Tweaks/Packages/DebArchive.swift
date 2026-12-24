//
//  DebArchive.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Compression
import Foundation

/// Reads Debian packages (`.deb`) so imported tweaks can be unpacked into
/// an app bundle before signing.
///
/// A `.deb` is an `ar` archive holding a control member and a `data.tar`
/// payload. KagiStore extracts the payload with its own tar reader and the
/// shared DEFLATE decoder; the xz/zstd/lzma variants xz and zstd use in
/// modern packages are reported as unsupported rather than silently
/// skipped.
public enum DebArchive {
    public enum DebError: Error, Equatable {
        case notAnArchive
        case missingPayload
        case unsupportedCompression(String)
        case malformedEntry(String)
    }

    /// One file or directory from the data archive. For a symlink the
    /// data holds the link target as UTF-8.
    public struct Entry: Equatable, Sendable {
        public let path: String
        public let data: Data
        public let isDirectory: Bool
        public let isSymlink: Bool

        public init(
            path: String, data: Data, isDirectory: Bool,
            isSymlink: Bool = false
        ) {
            self.path = path
            self.data = data
            self.isDirectory = isDirectory
            self.isSymlink = isSymlink
        }
    }

    /// Extracts every file from the package's `data.tar` payload.
    public static func entries(
        from packageURL: URL, maximumOutputBytes: Int = 1_073_741_824
    ) throws -> [Entry] {
        let archive = try Data(contentsOf: packageURL, options: [.mappedIfSafe])
        return try entries(from: archive, maximumOutputBytes: maximumOutputBytes)
    }

    /// Extracts every file from an in-memory `.deb`, with a hard cap on the
    /// decompressed tar. This is intended for untrusted imported packages.
    public static func entries(
        from archive: Data, maximumOutputBytes: Int = 1_073_741_824
    ) throws -> [Entry] {
        guard maximumOutputBytes >= 0 else { throw DebError.malformedEntry("invalid output limit") }
        let members = try arMembers(archive)
        guard let payload = members.first(where: { $0.name.hasPrefix("data.tar") }) else {
            throw DebError.missingPayload
        }
        let tarData = try decompress(payload.content, name: payload.name, maximumOutputBytes: maximumOutputBytes)
        return try tarEntries(tarData, maximumEntryCount: 100_000, maximumOutputBytes: maximumOutputBytes)
    }

    // MARK: - ar

    struct ARMember {
        let name: String
        let content: Data
    }

    static func arMembers(_ data: Data) throws -> [ARMember] {
        let magic = Data("!<arch>\n".utf8)
        guard data.starts(with: magic) else { throw DebError.notAnArchive }
        var offset = magic.count
        var members: [ARMember] = []
        var longNames: [UInt8] = []

        while offset + 60 <= data.count {
            try Task.checkCancellation()
            guard members.count < 10_000 else {
                throw DebError.malformedEntry("ar member count limit exceeded")
            }
            let header = data[offset..<(offset + 60)]
            let headerBytes = [UInt8](header)
            // Header fields are space-padded ASCII.
            func field(_ range: Range<Int>) -> String {
                String(decoding: headerBytes[range], as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)
            }
            guard headerBytes[58] == 0x60, headerBytes[59] == 0x0A else {
                throw DebError.malformedEntry("bad ar header")
            }
            let rawName = field(0..<16)
            guard let size = Int(field(48..<58)) else {
                throw DebError.malformedEntry("bad size")
            }
            let contentStart = offset + 60
            guard size >= 0, contentStart <= data.count,
                size <= data.count - contentStart
            else { throw DebError.malformedEntry("truncated member") }
            let contentEnd = contentStart + size
            let content = Data(data[contentStart..<contentEnd])

            var name = rawName
            if name == "//" {
                longNames = [UInt8](content)
            } else if name.hasPrefix("/"), let index = Int(name.dropFirst()) {
                // Reference into the long-name table: NUL-terminated string.
                let table = longNames
                guard index < table.count else {
                    throw DebError.malformedEntry("bad long name")
                }
                var end = index
                while end < table.count, table[end] != 0 { end += 1 }
                name = String(decoding: table[index..<end], as: UTF8.self)
            }
            if name.hasSuffix("/") { name = String(name.dropLast()) }

            if !name.isEmpty {
                members.append(ARMember(name: name, content: content))
            }
            offset = contentStart + size
            if offset % 2 == 1 { offset += 1 }  // ar pads members to even bytes
        }
        return members
    }

    // MARK: - Payload decompression

    static func decompress(
        _ content: Data, name: String, maximumOutputBytes: Int = 1_073_741_824
    ) throws -> Data {
        // Content detection wins over the member name, the way the payload
        // arrives: gzip, xz, raw LZMA, zstd, bzip2, or plain tar.
        if content.count >= 2, content[0] == 0x1F, content[1] == 0x8B {
            return try gunzip(content, maximumOutputBytes: maximumOutputBytes)
        }
        if content.count >= 6,
            [UInt8](content.prefix(6)) == [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
        {
            return try unxz(content, maximumOutputBytes: maximumOutputBytes)
        }
        if content.count >= 4,
            [UInt8](content.prefix(4)) == [0x28, 0xB5, 0x2F, 0xFD]
        {
            return try ZstdDecoder.decode(content, maximumOutputBytes: maximumOutputBytes)
        }
        if content.count >= 3, content[0] == 0x5D, content[1] == 0x00,
            content[2] == 0x00
        {
            return try unxz(content, maximumOutputBytes: maximumOutputBytes)  // raw LZMA alone stream
        }
        if content.count >= 3, content[0] == 0x42, content[1] == 0x5A,
            content[2] == 0x68
        {
            throw DebError.unsupportedCompression("bzip2")
        }

        if name == "data.tar" || name.hasSuffix(".tar") {
            guard content.count <= maximumOutputBytes else { throw ZstdDecoder.ZstdError.outputLimitExceeded }
            return content
        }
        if name.hasSuffix(".gz") {
            return try gunzip(content, maximumOutputBytes: maximumOutputBytes)
        }
        if name.hasSuffix(".xz") || name.hasSuffix(".lzma") {
            return try unxz(content, maximumOutputBytes: maximumOutputBytes)
        }
        if name.hasSuffix(".zst") || name.hasSuffix(".zstd") {
            return try ZstdDecoder.decode(content, maximumOutputBytes: maximumOutputBytes)
        }
        if name.hasSuffix(".lz4") || name.hasSuffix(".bz2") {
            throw DebError.unsupportedCompression(
                String(name.split(separator: ".").last ?? "unknown"))
        }
        guard content.count <= maximumOutputBytes else { throw ZstdDecoder.ZstdError.outputLimitExceeded }
        return content
    }

    /// Decodes xz and raw-LZMA payloads through the platform's LZMA
    /// decoder — the same route the signing engine takes on Apple
    /// platforms.
    static func unxz(_ data: Data, maximumOutputBytes: Int = 1_073_741_824) throws -> Data {
        guard maximumOutputBytes >= 0 else { throw ZstdDecoder.ZstdError.outputLimitExceeded }
        guard data.count >= 3 else { throw DebError.unsupportedCompression("xz") }
        var capacity = min(max(max(data.count * 4, 1 << 16), 1), maximumOutputBytes)
        for _ in 0..<8 {
            var out = [UInt8](repeating: 0, count: capacity)
            let written = data.withUnsafeBytes { source in
                out.withUnsafeMutableBufferPointer { destination in
                    guard let dst = destination.baseAddress,
                        let src = source.baseAddress
                    else { return 0 }
                    return compression_decode_buffer(
                        dst, capacity, src, source.count, nil, COMPRESSION_LZMA)
                }
            }
            if written > 0 {
                return Data(out.prefix(written))
            }
            guard capacity < maximumOutputBytes else { throw ZstdDecoder.ZstdError.outputLimitExceeded }
            capacity = min(maximumOutputBytes, max(capacity * 2, 1))
        }
        throw DebError.unsupportedCompression("xz")
    }

    /// Strips the gzip wrapper and inflates the DEFLATE stream inside.
    static func gunzip(_ data: Data, maximumOutputBytes: Int = 1_073_741_824) throws -> Data {
        guard data.count > 18, data[0] == 0x1F, data[1] == 0x8B, data[2] == 0x08 else {
            throw DebError.malformedEntry("not gzip")
        }
        let flags = data[3]
        var offset = 10
        if flags & 0x04 != 0 {  // FEXTRA
            guard offset + 2 <= data.count else { throw DebError.malformedEntry("gzip extra") }
            let extraLength = Int(data[offset]) | (Int(data[offset + 1]) << 8)
            offset += 2 + extraLength
        }
        if flags & 0x08 != 0 {  // FNAME
            while offset < data.count, data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x10 != 0 {  // FCOMMENT
            while offset < data.count, data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { offset += 2 }  // FHCRC
        guard offset + 8 <= data.count else { throw DebError.malformedEntry("gzip truncated") }

        let compressed = Data(data[offset..<(data.count - 8)])
        return try DeflateDecoder.inflate(compressed, maximumOutputBytes: maximumOutputBytes)
    }

    // MARK: - tar (ustar)

    static func tarEntries(
        _ data: Data, maximumEntryCount: Int = 100_000,
        maximumOutputBytes: Int = 1_073_741_824
    ) throws -> [Entry] {
        var entries: [Entry] = []
        var offset = 0
        var pendingLongName: String?
        var pendingLongLink: String?
        var processedEntries = 0
        guard maximumEntryCount >= 0, maximumOutputBytes >= 0 else {
            throw DebError.malformedEntry("invalid tar limits")
        }

        while offset + 512 <= data.count {
            try Task.checkCancellation()
            processedEntries += 1
            guard processedEntries <= maximumEntryCount else {
                throw DebError.malformedEntry("tar entry count limit exceeded")
            }
            let header = [UInt8](data[offset..<(offset + 512)])
            if header.allSatisfy({ $0 == 0 }) { break }  // end-of-archive block

            func octal(_ range: Range<Int>) -> Int? {
                let text = String(
                    decoding: header[range].prefix { $0 != 0 },
                    as: UTF8.self
                )
                .trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { return 0 }
                return Int(text, radix: 8)
            }

            let nameField = String(
                decoding: header[0..<100].prefix { $0 != 0 }, as: UTF8.self
            ).trimmingCharacters(in: .whitespaces)
            guard let size = octal(124..<136) else {
                throw DebError.malformedEntry("bad tar size")
            }
            let typeFlag = Character(UnicodeScalar(header[156]))
            let prefix = String(
                decoding: header[345..<500].prefix { $0 != 0 }, as: UTF8.self
            ).trimmingCharacters(in: .whitespaces)

            guard size >= 0, size <= maximumOutputBytes,
                offset <= data.count - 512, size <= data.count - offset - 512
            else { throw DebError.malformedEntry("tar entry exceeds archive bounds") }
            guard entries.count < maximumEntryCount else {
                throw DebError.malformedEntry("tar entry count limit exceeded")
            }
            let dataStart = offset + 512
            let dataEnd = dataStart + size
            let content = Data(data[dataStart..<dataEnd])

            switch typeFlag {
            case "L":  // GNU long name
                pendingLongName = String(data: content, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            case "K":  // GNU long link target
                pendingLongLink = String(data: content, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            case "x", "g":  // pax extended header — path overrides
                for (key, value) in paxRecords(content) {
                    if key == "path" {
                        pendingLongName = value
                    } else if key == "linkpath" {
                        pendingLongLink = value
                    }
                }
            case "2":  // symbolic link — the target lives in the header
                let path = pendingLongName ?? joinedPath(prefix: prefix, name: nameField)
                let headerTarget = String(
                    decoding: header[157..<257].prefix { $0 != 0 }, as: UTF8.self
                ).trimmingCharacters(in: .whitespaces)
                let target =
                    pendingLongLink
                    ?? (headerTarget.isEmpty ? nil : headerTarget)
                if let path, let target {
                    guard !ZipArchiveReader.symlinkTarget(target, escapes: path) else {
                        throw DebError.malformedEntry(
                            "unsafe symlink target in archive: \(path)")
                    }
                    entries.append(
                        Entry(
                            path: path, data: Data(target.utf8),
                            isDirectory: false, isSymlink: true))
                }
                pendingLongName = nil
                pendingLongLink = nil
            case "5":
                let path = pendingLongName ?? joinedPath(prefix: prefix, name: nameField)
                if let path { entries.append(Entry(path: path, data: Data(), isDirectory: true)) }
                pendingLongName = nil
                pendingLongLink = nil
            case "0", "\0", "7":
                let path = pendingLongName ?? joinedPath(prefix: prefix, name: nameField)
                if let path {
                    entries.append(Entry(path: path, data: content, isDirectory: false))
                }
                pendingLongName = nil
                pendingLongLink = nil
            default:  // devices, fifos, and the rest are not needed for tweaks
                pendingLongName = nil
                pendingLongLink = nil
            }

            offset = dataEnd
            let padding = (512 - (size % 512)) % 512
            offset += padding
        }
        return entries
    }

    private static func joinedPath(prefix: String, name: String) -> String? {
        let path = prefix.isEmpty ? name : "\(prefix)/\(name)"
        guard !path.isEmpty, !path.hasPrefix("/") else { return nil }
        // Same rule the payload walker uses: no climbing, ever.
        if path == ".." || path.contains("../") || path.hasSuffix("/..") {
            return nil
        }
        return path
    }

    /// A pax extended header's `key=value` records: `%d key=value\n`
    /// where the decimal length includes itself.
    private static func paxRecords(_ content: Data) -> [(String, String)] {
        var records: [(String, String)] = []
        var index = 0
        let bytes = [UInt8](content)
        while index < bytes.count {
            guard let space = bytes[index...].firstIndex(of: 0x20) else { break }
            let lengthText = String(decoding: bytes[index..<space], as: UTF8.self)
            guard let length = Int(lengthText), length > 0,
                index + length <= bytes.count
            else { break }
            let record = String(
                decoding: bytes[(space + 1)..<(index + length - 1)],
                as: UTF8.self)
            if let equals = record.firstIndex(of: "=") {
                records.append(
                    (
                        String(record[record.startIndex..<equals]),
                        String(record[record.index(after: equals)...])
                    ))
            }
            index += length
        }
        return records
    }
}
