//
//  RemoteXPCHPACKDecoder.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Bounded HPACK decoder for HTTP/2 response header blocks.
///
/// This implementation supports indexed fields, literal fields with
/// incremental indexing, literal fields without indexing/never-indexed, and
/// dynamic-table size updates. Huffman-coded strings are rejected explicitly;
/// callers must not treat a block as decoded when this decoder throws.
public struct RemoteXPCHPACKDecoder: Sendable {
    public struct HeaderField: Equatable, Sendable {
        public let name: String
        public let value: String

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }

        fileprivate var tableSize: Int { name.utf8.count + value.utf8.count + 32 }
    }

    public enum DecoderError: Error, Equatable, Sendable {
        case truncatedInput
        case invalidIndex
        case invalidInteger
        case integerOverflow
        case invalidUTF8
        case invalidHuffman
        case invalidTableSize
        case tableSizeUpdateAfterHeader
        case headerListTooLarge
        case tooManyHeaders
        case stringTooLarge
        case emptyName
    }

    public static let defaultMaximumDynamicTableSize = 4_096
    public static let hardMaximumDynamicTableSize = 65_536
    public static let defaultMaximumHeaderListSize = 64 * 1_024
    public static let defaultMaximumHeaderCount = 256
    public static let defaultMaximumStringSize = 16 * 1_024

    private var dynamicTable: [HeaderField] = []
    private var dynamicTableSize = 0
    private var maximumDynamicTableSize: Int
    private var allowedMaximumDynamicTableSize: Int
    private let maximumHeaderListSize: Int
    private let maximumHeaderCount: Int
    private let maximumStringSize: Int

    public init(
        maximumDynamicTableSize: Int = Self.defaultMaximumDynamicTableSize,
        maximumHeaderListSize: Int = Self.defaultMaximumHeaderListSize,
        maximumHeaderCount: Int = Self.defaultMaximumHeaderCount,
        maximumStringSize: Int = Self.defaultMaximumStringSize
    ) {
        let safeTableLimit = min(max(0, maximumDynamicTableSize), Self.hardMaximumDynamicTableSize)
        self.maximumDynamicTableSize = safeTableLimit
        self.allowedMaximumDynamicTableSize = safeTableLimit
        self.maximumHeaderListSize = max(0, maximumHeaderListSize)
        self.maximumHeaderCount = max(0, maximumHeaderCount)
        self.maximumStringSize = max(0, maximumStringSize)
    }

    public mutating func setAllowedMaximumDynamicTableSize(_ size: Int) throws {
        guard size >= 0, size <= Self.hardMaximumDynamicTableSize else {
            throw DecoderError.invalidTableSize
        }
        allowedMaximumDynamicTableSize = size
        if maximumDynamicTableSize > size {
            maximumDynamicTableSize = size
            evictToLimit()
        }
    }

    public mutating func reset() {
        dynamicTable.removeAll(keepingCapacity: false)
        dynamicTableSize = 0
        maximumDynamicTableSize = min(allowedMaximumDynamicTableSize, Self.defaultMaximumDynamicTableSize)
    }

    public mutating func decode(_ block: Data) throws -> [HeaderField] {
        var cursor = 0
        var headers: [HeaderField] = []
        var headerListSize = 0
        var sawHeaderRepresentation = false

        while cursor < block.count {
            let first = block[cursor]
            let field: HeaderField

            if first & 0x80 != 0 {
                let index = try Self.readInteger(block, cursor: &cursor, prefixBits: 7)
                field = try lookup(index)
                sawHeaderRepresentation = true
                try append(field, to: &headers, listSize: &headerListSize)
            } else if first & 0x40 != 0 {
                let nameIndex = try Self.readInteger(block, cursor: &cursor, prefixBits: 6)
                let name = try readName(block, cursor: &cursor, index: nameIndex)
                let value = try Self.readString(block, cursor: &cursor, maximumSize: maximumStringSize)
                field = HeaderField(name: name, value: value)
                guard !name.isEmpty else { throw DecoderError.emptyName }
                sawHeaderRepresentation = true
                insert(field)
                try append(field, to: &headers, listSize: &headerListSize)
            } else if first & 0x20 != 0 {
                guard !sawHeaderRepresentation else { throw DecoderError.tableSizeUpdateAfterHeader }
                let newSize = try Self.readInteger(block, cursor: &cursor, prefixBits: 5)
                guard newSize <= allowedMaximumDynamicTableSize,
                    newSize <= Self.hardMaximumDynamicTableSize
                else {
                    throw DecoderError.invalidTableSize
                }
                maximumDynamicTableSize = newSize
                evictToLimit()
                continue
            } else {
                let nameIndex = try Self.readInteger(block, cursor: &cursor, prefixBits: 4)
                let name = try readName(block, cursor: &cursor, index: nameIndex)
                let value = try Self.readString(block, cursor: &cursor, maximumSize: maximumStringSize)
                field = HeaderField(name: name, value: value)
                guard !name.isEmpty else { throw DecoderError.emptyName }
                sawHeaderRepresentation = true
                try append(field, to: &headers, listSize: &headerListSize)
            }
        }
        return headers
    }

    private mutating func readName(_ data: Data, cursor: inout Int, index: Int) throws -> String {
        if index == 0 {
            return try Self.readString(data, cursor: &cursor, maximumSize: maximumStringSize)
        }
        let field = try lookup(index)
        return field.name
    }

    private func lookup(_ index: Int) throws -> HeaderField {
        guard index > 0 else { throw DecoderError.invalidIndex }
        if index <= Self.staticTable.count { return Self.staticTable[index - 1] }
        let dynamicIndex = index - Self.staticTable.count - 1
        guard dynamicIndex >= 0, dynamicIndex < dynamicTable.count else {
            throw DecoderError.invalidIndex
        }
        return dynamicTable[dynamicIndex]
    }

    private mutating func append(
        _ field: HeaderField,
        to headers: inout [HeaderField],
        listSize: inout Int
    ) throws {
        guard headers.count < maximumHeaderCount else { throw DecoderError.tooManyHeaders }
        let (nextSize, overflow) = listSize.addingReportingOverflow(field.tableSize)
        guard !overflow, nextSize <= maximumHeaderListSize else {
            throw DecoderError.headerListTooLarge
        }
        listSize = nextSize
        headers.append(field)
    }

    private mutating func insert(_ field: HeaderField) {
        let size = field.tableSize
        guard size <= maximumDynamicTableSize else {
            dynamicTable.removeAll(keepingCapacity: true)
            dynamicTableSize = 0
            return
        }
        dynamicTable.insert(field, at: 0)
        dynamicTableSize += size
        evictToLimit()
    }

    private mutating func evictToLimit() {
        while dynamicTableSize > maximumDynamicTableSize, let last = dynamicTable.popLast() {
            dynamicTableSize -= last.tableSize
        }
    }

    private static func readInteger(
        _ data: Data,
        cursor: inout Int,
        prefixBits: UInt8
    ) throws -> Int {
        guard cursor < data.count, (1...8).contains(prefixBits) else {
            throw DecoderError.truncatedInput
        }
        let mask = UInt8((1 << prefixBits) - 1)
        var value = UInt64(data[cursor] & mask)
        cursor += 1
        if value < UInt64(mask) { return Int(value) }

        var shift: UInt64 = 0
        while true {
            guard cursor < data.count else { throw DecoderError.truncatedInput }
            let byte = data[cursor]
            cursor += 1
            let part = UInt64(byte & 0x7f)
            guard shift < 64, part <= (UInt64.max >> shift) else {
                throw DecoderError.integerOverflow
            }
            let addition = part << shift
            let (sum, overflow) = value.addingReportingOverflow(addition)
            guard !overflow else { throw DecoderError.integerOverflow }
            value = sum
            if byte & 0x80 == 0 { break }
            shift += 7
            guard shift <= 56 else { throw DecoderError.integerOverflow }
        }
        guard value <= UInt64(Int.max) else { throw DecoderError.integerOverflow }
        return Int(value)
    }

    private static func readString(
        _ data: Data,
        cursor: inout Int,
        maximumSize: Int
    ) throws -> String {
        guard cursor < data.count else { throw DecoderError.truncatedInput }
        let huffman = data[cursor] & 0x80 != 0
        let length = try readInteger(data, cursor: &cursor, prefixBits: 7)
        guard length <= maximumSize else { throw DecoderError.stringTooLarge }
        guard cursor <= data.count, length <= data.count - cursor else {
            throw DecoderError.truncatedInput
        }
        let encoded = Data(data[cursor..<(cursor + length)])
        cursor += length
        let decoded =
            huffman
            ? try decodeHuffman(encoded, maximumSize: maximumSize)
            : encoded
        guard let value = String(data: decoded, encoding: .utf8) else {
            throw DecoderError.invalidUTF8
        }
        return value
    }

    private struct HuffmanNode {
        var zero: Int = -1
        var one: Int = -1
        var symbol: Int = -1
    }

    private static let huffmanCodebookData = Data(
        base64Encoded:
            "AAAf+A0Af//YFw///+IcD///4xwP///kHA///+UcD///5hwP///nHA///+gcAP//6hg////8Hg///+kcD///6hw////9Hg///+scD///7BwP///tHA///+4cD///7xwP///wHA////EcD///8hw////+Hg////McD///9BwP///1HA////YcD///9xwP///4HA////kcD///+hwP///7HAAAABQGAAAD+AoAAAP5CgAAD/oMAAAf+Q0AAAAVBgAAAPgIAAAH+gsAAAP6CgAAA/sKAAAA+QgAAAf7CwAAAPoIAAAAFgYAAAAXBgAAABgGAAAAAAUAAAABBQAAAAIFAAAAGQYAAAAaBgAAABsGAAAAHAYAAAAdBgAAAB4GAAAAHwYAAABcBwAAAPsIAAB//A8AAAAgBgAAD/sMAAAD/AoAAB/6DQAAACEGAAAAXQcAAABeBwAAAF8HAAAAYAcAAABhBwAAAGIHAAAAYwcAAABkBwAAAGUHAAAAZgcAAABnBwAAAGgHAAAAaQcAAABqBwAAAGsHAAAAbAcAAABtBwAAAG4HAAAAbwcAAABwBwAAAHEHAAAAcgcAAAD8CAAAAHMHAAAA/QgAAB/7DQAH//ATAAAf/A0AAD/8DgAAACIGAAB//Q8AAAADBQAAACMGAAAABAUAAAAkBgAAAAUFAAAAJQYAAAAmBgAAACcGAAAABgUAAAB0BwAAAHUHAAAAKAYAAAApBgAAACoGAAAABwUAAAArBgAAAHYHAAAALAYAAAAIBQAAAAkFAAAALQYAAAB3BwAAAHgHAAAAeQcAAAB6BwAAAHsHAAB//g8AAAf8CwAAP/0OAAAf/Q0P///8HAAP/+YUAD//0hYAD//nFAAP/+gUAD//0xYAP//UFgA//9UWAH//2RcAP//WFgB//9oXAH//2xcAf//cFwB//90XAH//3hcA///rGAB//98XAP//7BgA///tGAA//9cWAH//4BcA///uGAB//+EXAH//4hcAf//jFwB//+QXAB//3BUAP//YFgB//+UXAD//2RYAf//mFwB//+cXAP//7xgAP//aFgAf/90VAA//6RQAP//bFgA//9wWAH//6BcAf//pFwAf/94VAH//6hcAP//dFgA//94WAP//8BgAH//fFQA//98WAH//6xcAf//sFwAf/+AVAB//4RUAP//gFgAf/+IVAH//7RcAP//hFgB//+4XAH//7xcAD//qFAA//+IWAD//4xYAP//kFgB///AXAD//5RYAP//mFgB///EXA///4BoD///hGgAP/+sUAAf/8RMAP//nFgB///IXAD//6BYB///sGQP//+IaA///4xoD///kGgf//94bB///3xsD///lGgD///EYAf//7RkAB//yEwAf/+MVA///5hoH///gGwf//+EbA///5xoH///iGwD///IYAB//5BUAH//lFQP//+gaA///6RoP///9HAf//+MbB///5BsH///lGwAP/+wUAP//8xgAD//tFAAf/+YVAD//6RYAH//nFQAf/+gVAH//8xcAP//qFgA//+sWAf//7hkB///vGQD///QYAP//9RgD///qGgB///QXA///6xoH///mGwP//+waA///7RoH///nGwf//+gbB///6RsH///qGwf//+sbD////hwH///sGwf//+0bB///7hsH///vGwf///AbA///7ho/////Hg=="
    )!
    private static let huffmanTrie: [HuffmanNode] = {
        let bytes = Array(huffmanCodebookData)
        var nodes = [HuffmanNode()]
        for symbol in 0..<257 {
            let offset = symbol * 5
            let code =
                (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
                | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
            let bitCount = Int(bytes[offset + 4])
            var node = 0
            for bitOffset in stride(from: bitCount - 1, through: 0, by: -1) {
                let bit = (code >> UInt32(bitOffset)) & 1
                let next = bit == 0 ? nodes[node].zero : nodes[node].one
                if next == -1 {
                    let created = nodes.count
                    nodes.append(HuffmanNode())
                    if bit == 0 { nodes[node].zero = created } else { nodes[node].one = created }
                    node = created
                } else {
                    node = next
                }
            }
            nodes[node].symbol = symbol
        }
        return nodes
    }()

    private static func decodeHuffman(_ input: Data, maximumSize: Int) throws -> Data {
        var output = Data()
        output.reserveCapacity(min(input.count * 2, maximumSize))
        var node = 0
        var trailingBits = 0
        var trailingAllOnes = true

        for byte in input {
            for shift in stride(from: 7, through: 0, by: -1) {
                let bit = (byte >> UInt8(shift)) & 1
                let next = bit == 0 ? huffmanTrie[node].zero : huffmanTrie[node].one
                guard next >= 0 else { throw DecoderError.invalidHuffman }
                node = next
                trailingBits += 1
                if bit == 0 { trailingAllOnes = false }
                let symbol = huffmanTrie[node].symbol
                if symbol >= 0 {
                    guard symbol != 256 else { throw DecoderError.invalidHuffman }
                    guard output.count < maximumSize else { throw DecoderError.stringTooLarge }
                    output.append(UInt8(symbol))
                    node = 0
                    trailingBits = 0
                    trailingAllOnes = true
                }
            }
        }
        if node != 0 {
            guard trailingBits <= 7, trailingAllOnes else {
                throw DecoderError.invalidHuffman
            }
        }
        return output
    }

    /// RFC 7541 Appendix A, one-based HPACK static-table index order.
    private static let staticTable: [HeaderField] = [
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
