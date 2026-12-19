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

    /// One file or directory from the data archive.
    public struct Entry: Equatable, Sendable {
        public let path: String
        public let data: Data
        public let isDirectory: Bool

        public init(path: String, data: Data, isDirectory: Bool) {
            self.path = path
            self.data = data
            self.isDirectory = isDirectory
        }
    }

    /// Extracts every file from the package's `data.tar` payload.
    public static func entries(from packageURL: URL) throws -> [Entry] {
        let archive = try Data(contentsOf: packageURL)
        return try entries(from: archive)
    }

    /// Extracts every file from an in-memory `.deb`.
    public static func entries(from archive: Data) throws -> [Entry] {
        let members = try arMembers(archive)
        guard let payload = members.first(where: { $0.name.hasPrefix("data.tar") }) else {
            throw DebError.missingPayload
        }
        let tarData = try decompress(payload.content, name: payload.name)
        return try tarEntries(tarData)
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
            let contentEnd = min(contentStart + size, data.count)
            guard contentStart <= contentEnd else {
                throw DebError.malformedEntry("truncated member")
            }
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
            if offset % 2 == 1 { offset += 1 } // ar pads members to even bytes
        }
        return members
    }

    // MARK: - Payload decompression

    static func decompress(_ content: Data, name: String) throws -> Data {
        if name == "data.tar" || name.hasSuffix(".tar") {
            return content
        }
        if name.hasSuffix(".gz") {
            return try gunzip(content)
        }
        if name.hasSuffix(".xz") {
            throw DebError.unsupportedCompression("xz")
        }
        if name.hasSuffix(".zst") || name.hasSuffix(".zstd") {
            throw DebError.unsupportedCompression("zstd")
        }
        if name.hasSuffix(".lzma") || name.hasSuffix(".lz4") || name.hasSuffix(".bz2") {
            throw DebError.unsupportedCompression(String(name.split(separator: ".").last ?? "unknown"))
        }
        throw DebError.unsupportedCompression(name)
    }

    /// Strips the gzip wrapper and inflates the DEFLATE stream inside.
    static func gunzip(_ data: Data) throws -> Data {
        guard data.count > 18, data[0] == 0x1F, data[1] == 0x8B, data[2] == 0x08 else {
            throw DebError.malformedEntry("not gzip")
        }
        let flags = data[3]
        var offset = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard offset + 2 <= data.count else { throw DebError.malformedEntry("gzip extra") }
            let extraLength = Int(data[offset]) | (Int(data[offset + 1]) << 8)
            offset += 2 + extraLength
        }
        if flags & 0x08 != 0 { // FNAME
            while offset < data.count, data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x10 != 0 { // FCOMMENT
            while offset < data.count, data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { offset += 2 } // FHCRC
        guard offset + 8 <= data.count else { throw DebError.malformedEntry("gzip truncated") }

        let compressed = Data(data[offset..<(data.count - 8)])
        return try DeflateDecoder.inflate(compressed)
    }

    // MARK: - tar (ustar)

    static func tarEntries(_ data: Data) throws -> [Entry] {
        var entries: [Entry] = []
        var offset = 0
        var pendingLongName: String?

        while offset + 512 <= data.count {
            let header = [UInt8](data[offset..<(offset + 512)])
            if header.allSatisfy({ $0 == 0 }) { break } // end-of-archive block

            func octal(_ range: Range<Int>) -> Int? {
                let text = String(decoding: header[range], as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { return 0 }
                return Int(text, radix: 8)
            }

            let nameField = String(decoding: header[0..<100], as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            guard let size = octal(124..<136) else {
                throw DebError.malformedEntry("bad tar size")
            }
            let typeFlag = Character(UnicodeScalar(header[156]))
            let prefix = String(decoding: header[345..<500], as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)

            let dataStart = offset + 512
            let dataEnd = min(dataStart + size, data.count)
            let content = Data(data[dataStart..<dataEnd])

            switch typeFlag {
            case "L": // GNU long name
                pendingLongName = String(data: content, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            case "x", "g": // pax extended header — metadata only, skip
                break
            case "5":
                let path = pendingLongName ?? joinedPath(prefix: prefix, name: nameField)
                if let path { entries.append(Entry(path: path, data: Data(), isDirectory: true)) }
                pendingLongName = nil
            case "0", "\0", "7":
                let path = pendingLongName ?? joinedPath(prefix: prefix, name: nameField)
                if let path {
                    entries.append(Entry(path: path, data: content, isDirectory: false))
                }
                pendingLongName = nil
            default: // symlinks, devices, and the rest are not needed for tweaks
                pendingLongName = nil
            }

            offset = dataEnd
            let padding = (512 - (size % 512)) % 512
            offset += padding
        }
        return entries
    }

    private static func joinedPath(prefix: String, name: String) -> String? {
        let path = prefix.isEmpty ? name : "\(prefix)/\(name)"
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("../") else { return nil }
        return path
    }
}
