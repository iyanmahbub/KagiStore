//
//  RemoteXPCHTTP2RequestEncoder.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Bounded HPACK request encoder and HTTP/2 HEADERS frame splitter.
/// It intentionally uses literal-without-indexing representations only, so
/// requests cannot mutate compression state and never require a dynamic table.
public enum RemoteXPCHTTP2RequestEncoder {
    public enum EncoderError: Error, Equatable, Sendable {
        case invalidStreamIdentifier
        case invalidFrameSize
        case tooManyHeaders
        case headerBlockTooLarge
        case invalidHeaderName
        case invalidHeaderValue
        case pseudoHeaderAfterRegular
        case duplicatePseudoHeader(String)
        case missingRequiredPseudoHeader(String)
        case forbiddenHeader(String)
    }

    public static let maximumHeaderCount = 128
    public static let maximumHeaderBlockSize = 64 * 1_024

    public static func encode(
        _ fields: [RemoteXPCHPACKDecoder.HeaderField],
        streamIdentifier: UInt32,
        endStream: Bool = false,
        maximumFrameSize: Int = RemoteXPCHTTP2FrameCodec.defaultMaximumFrameSize
    ) throws -> [RemoteXPCHTTP2Frame] {
        guard streamIdentifier > 0, streamIdentifier <= 0x7fff_ffff,
            streamIdentifier & 1 == 1
        else {
            throw EncoderError.invalidStreamIdentifier
        }
        guard (1...RemoteXPCHTTP2FrameCodec.maximumAllowedFrameSize).contains(maximumFrameSize) else {
            throw EncoderError.invalidFrameSize
        }
        let block = try encodeHeaderBlock(fields)
        var frames: [RemoteXPCHTTP2Frame] = []
        var offset = 0
        repeat {
            let end = min(offset + maximumFrameSize, block.count)
            let payload = Data(block[offset..<end])
            let isLast = end == block.count
            var flags: UInt8 = isLast ? 0x4 : 0
            if frames.isEmpty && endStream { flags |= 0x1 }
            frames.append(
                RemoteXPCHTTP2Frame(
                    type: frames.isEmpty ? 0x1 : 0x9,
                    flags: flags,
                    streamIdentifier: streamIdentifier,
                    payload: payload))
            offset = end
        } while offset < block.count
        return frames
    }

    public static func encodeHeaderBlock(
        _ fields: [RemoteXPCHPACKDecoder.HeaderField]
    ) throws -> Data {
        guard !fields.isEmpty, fields.count <= maximumHeaderCount else {
            throw EncoderError.tooManyHeaders
        }
        var regularSeen = false
        var pseudoNames = Set<String>()
        var hasMethod = false
        var hasPath = false
        var hasScheme = false
        var hasAuthority = false
        var aggregate = 0
        var result = Data()

        for field in fields {
            let name = field.name
            let value = field.value
            aggregate += name.utf8.count + value.utf8.count
            guard aggregate <= maximumHeaderBlockSize else {
                throw EncoderError.headerBlockTooLarge
            }
            let validName =
                name.first == ":"
                ? [":method", ":scheme", ":authority", ":path", ":protocol"].contains(name)
                : name.utf8.allSatisfy(isValidNameByte)
            guard !name.isEmpty, name == name.lowercased(), validName else {
                throw EncoderError.invalidHeaderName
            }
            guard
                !value.unicodeScalars.contains(where: {
                    $0.value == 0 || $0.value == 10 || $0.value == 13
                })
            else {
                throw EncoderError.invalidHeaderValue
            }

            if name.first == ":" {
                guard !regularSeen else { throw EncoderError.pseudoHeaderAfterRegular }
                guard [":method", ":scheme", ":authority", ":path", ":protocol"].contains(name) else {
                    throw EncoderError.invalidHeaderName
                }
                guard pseudoNames.insert(name).inserted else {
                    throw EncoderError.duplicatePseudoHeader(name)
                }
                if name == ":method" { hasMethod = true }
                if name == ":path" { hasPath = true }
                if name == ":scheme" { hasScheme = true }
                if name == ":authority" { hasAuthority = true }
            } else {
                regularSeen = true
                if ["connection", "proxy-connection", "keep-alive", "transfer-encoding", "upgrade"].contains(name) {
                    throw EncoderError.forbiddenHeader(name)
                }
                if name == "te" && value.trimmingCharacters(in: .whitespaces).lowercased() != "trailers" {
                    throw EncoderError.forbiddenHeader(name)
                }
            }

            try append(field, to: &result)
        }

        guard hasMethod else { throw EncoderError.missingRequiredPseudoHeader(":method") }
        guard hasPath else { throw EncoderError.missingRequiredPseudoHeader(":path") }
        guard hasScheme || hasAuthority else {
            throw EncoderError.missingRequiredPseudoHeader(":scheme or :authority")
        }
        guard result.count <= maximumHeaderBlockSize else {
            throw EncoderError.headerBlockTooLarge
        }
        return result
    }

    private static func append(
        _ field: RemoteXPCHPACKDecoder.HeaderField,
        to data: inout Data
    ) throws {
        if let exact = staticTable.firstIndex(where: {
            $0.name == field.name && $0.value == field.value
        }) {
            appendInteger(exact + 1, prefixBits: 7, marker: 0x80, to: &data)
            return
        }

        let nameIndex = staticTable.firstIndex(where: { $0.name == field.name }).map { $0 + 1 } ?? 0
        appendInteger(nameIndex, prefixBits: 4, marker: 0x00, to: &data)
        if nameIndex == 0 {
            appendString(field.name, to: &data)
        }
        appendString(field.value, to: &data)
    }

    private static func appendString(_ value: String, to data: inout Data) {
        let bytes = Data(value.utf8)
        appendInteger(bytes.count, prefixBits: 7, marker: 0x00, to: &data)
        data.append(bytes)
    }

    private static func appendInteger(
        _ value: Int,
        prefixBits: UInt8,
        marker: UInt8,
        to data: inout Data
    ) {
        let mask = (1 << prefixBits) - 1
        if value < mask {
            data.append(marker | UInt8(value))
            return
        }
        data.append(marker | UInt8(mask))
        var remaining = value - mask
        while remaining >= 128 {
            data.append(UInt8((remaining & 0x7f) | 0x80))
            remaining >>= 7
        }
        data.append(UInt8(remaining))
    }

    private static func isValidNameByte(_ byte: UInt8) -> Bool {
        if (97...122).contains(byte) || (48...57).contains(byte) { return true }
        return [33, 35, 36, 37, 38, 39, 42, 43, 45, 46, 94, 95, 96, 124, 126].contains(byte)
    }

    /// RFC 7541 Appendix A static table, one-based index order.
    private static let staticTable: [RemoteXPCHPACKDecoder.HeaderField] = [
        .init(name: ":authority", value: ""),
        .init(name: ":method", value: "GET"),
        .init(name: ":method", value: "POST"),
        .init(name: ":path", value: "/"),
        .init(name: ":path", value: "/index.html"),
        .init(name: ":scheme", value: "http"),
        .init(name: ":scheme", value: "https"),
        .init(name: ":status", value: "200"),
        .init(name: ":status", value: "204"),
        .init(name: ":status", value: "206"),
        .init(name: ":status", value: "304"),
        .init(name: ":status", value: "400"),
        .init(name: ":status", value: "404"),
        .init(name: ":status", value: "500"),
        .init(name: "accept-charset", value: ""),
        .init(name: "accept-encoding", value: "gzip, deflate"),
        .init(name: "accept-language", value: ""),
        .init(name: "accept-ranges", value: ""),
        .init(name: "accept", value: ""),
        .init(name: "access-control-allow-origin", value: ""),
        .init(name: "age", value: ""),
        .init(name: "allow", value: ""),
        .init(name: "authorization", value: ""),
        .init(name: "cache-control", value: ""),
        .init(name: "content-disposition", value: ""),
        .init(name: "content-encoding", value: ""),
        .init(name: "content-language", value: ""),
        .init(name: "content-length", value: ""),
        .init(name: "content-location", value: ""),
        .init(name: "content-range", value: ""),
        .init(name: "content-type", value: ""),
        .init(name: "cookie", value: ""),
        .init(name: "date", value: ""),
        .init(name: "etag", value: ""),
        .init(name: "expect", value: ""),
        .init(name: "expires", value: ""),
        .init(name: "from", value: ""),
        .init(name: "host", value: ""),
        .init(name: "if-match", value: ""),
        .init(name: "if-modified-since", value: ""),
        .init(name: "if-none-match", value: ""),
        .init(name: "if-range", value: ""),
        .init(name: "if-unmodified-since", value: ""),
        .init(name: "last-modified", value: ""),
        .init(name: "link", value: ""),
        .init(name: "location", value: ""),
        .init(name: "max-forwards", value: ""),
        .init(name: "proxy-authenticate", value: ""),
        .init(name: "proxy-authorization", value: ""),
        .init(name: "range", value: ""),
        .init(name: "referer", value: ""),
        .init(name: "refresh", value: ""),
        .init(name: "retry-after", value: ""),
        .init(name: "server", value: ""),
        .init(name: "set-cookie", value: ""),
        .init(name: "strict-transport-security", value: ""),
        .init(name: "transfer-encoding", value: ""),
        .init(name: "user-agent", value: ""),
        .init(name: "vary", value: ""),
        .init(name: "via", value: ""),
        .init(name: "www-authenticate", value: ""),
    ]
}
