// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain

// MARK: - Minimal DER Reader & Writer

enum ASN1Error: Error {
    case truncated
    case invalidLength
    case unexpectedTag
}

struct ASN1Node: Sendable {
    let tag: UInt8
    let value: Data
    let fullTLV: Data
}

enum ASN1Reader {
    static func readNode(from data: Data, offset: Int = 0) throws -> ASN1Node {
        let (node, _) = try readNodeWithNextOffset(from: data, offset: offset)
        return node
    }

    static func readChildren(of node: ASN1Node) throws -> [ASN1Node] {
        var children: [ASN1Node] = []
        var offset = 0
        while offset < node.value.count {
            let (child, next) = try readNodeWithNextOffset(from: node.value, offset: offset)
            children.append(child)
            offset = next
        }
        return children
    }

    private static func readNodeWithNextOffset(from data: Data, offset: Int) throws -> (ASN1Node, Int) {
        let bytes = [UInt8](data)
        guard offset + 2 <= bytes.count else { throw ASN1Error.truncated }
        let tag = bytes[offset]
        let firstLen = bytes[offset + 1]
        var headerLength = 2
        var contentLength = 0

        if (firstLen & 0x80) == 0 {
            contentLength = Int(firstLen)
        } else {
            let octets = Int(firstLen & 0x7F)
            guard octets > 0, octets <= 4, offset + 2 + octets <= bytes.count else {
                throw ASN1Error.invalidLength
            }
            for idx in 0..<octets {
                contentLength = (contentLength << 8) | Int(bytes[offset + 2 + idx])
            }
            headerLength += octets
        }

        let end = offset + headerLength + contentLength
        guard end <= bytes.count else { throw ASN1Error.truncated }
        let startIdx = data.startIndex.advanced(by: offset)
        let valueStartIdx = data.startIndex.advanced(by: offset + headerLength)
        let endIdx = data.startIndex.advanced(by: end)

        let node = ASN1Node(
            tag: tag,
            value: data.subdata(in: valueStartIdx..<endIdx),
            fullTLV: data.subdata(in: startIdx..<endIdx)
        )
        return (node, end)
    }
}

enum ASN1Writer {
    static func tlv(tag: UInt8, value: Data) -> Data {
        var out = Data([tag])
        let length = value.count
        if length < 0x80 {
            out.append(UInt8(length))
        } else {
            var lengthBytes: [UInt8] = []
            var remaining = length
            while remaining > 0 {
                lengthBytes.insert(UInt8(remaining & 0xFF), at: 0)
                remaining >>= 8
            }
            out.append(0x80 | UInt8(lengthBytes.count))
            out.append(contentsOf: lengthBytes)
        }
        out.append(value)
        return out
    }

    static func sequence(_ elements: [Data]) -> Data {
        var payload = Data()
        for element in elements {
            payload.append(element)
        }
        return tlv(tag: 0x30, value: payload)
    }
}
