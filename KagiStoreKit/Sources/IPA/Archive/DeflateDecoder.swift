//
//  DeflateDecoder.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A raw DEFLATE (RFC 1951) decompressor.
///
/// ZIP packages store their entries as raw deflate streams, and KagiStore
/// reads them without any platform compression library so the archive layer
/// behaves identically everywhere the package builds. The decoder supports
/// all three block types — stored, fixed Huffman, and dynamic Huffman —
/// including back-references across block boundaries.
public enum DeflateDecoder {
    public enum DecodeError: Error, Equatable {
        case truncatedInput
        case invalidBlockType
        case invalidStoredLength
        case invalidCodeLengths
        case invalidHuffmanCode
        case invalidLengthOrDistance
        case distanceTooFar
        case outputLimitExceeded
    }

    /// Inflates `compressed` and returns the plain bytes.
    ///
    /// - Parameter expectedSize: the uncompressed size from the ZIP central
    ///   directory, used to pre-size the output buffer.
    /// - Parameter maximumOutputBytes: hard output cap for untrusted streams.
    public static func inflate(
        _ compressed: Data,
        expectedSize: Int? = nil,
        maximumOutputBytes: Int? = nil
    ) throws -> Data {
        if let expectedSize, expectedSize < 0 { throw DecodeError.outputLimitExceeded }
        if let maximumOutputBytes, maximumOutputBytes < 0 {
            throw DecodeError.outputLimitExceeded
        }
        let cap = maximumOutputBytes ?? Int.max
        var reader = BitReader(compressed)
        var output = [UInt8]()
        let reserve = min(max(expectedSize ?? compressed.count * 3, 0), cap)
        output.reserveCapacity(reserve)

        var isFinal = false
        while !isFinal {
            isFinal = try reader.readBits(1) == 1
            let blockType = try reader.readBits(2)
            switch blockType {
            case 0:
                try inflateStored(
                    from: &reader, into: &output,
                    maximumOutputBytes: cap)
            case 1:
                try inflateCompressed(
                    from: &reader, into: &output,
                    literals: Self.fixedLiteralTree(),
                    distances: Self.fixedDistanceTree(),
                    maximumOutputBytes: cap)
            case 2:
                let (literals, distances) = try readDynamicTrees(from: &reader)
                try inflateCompressed(
                    from: &reader, into: &output,
                    literals: literals, distances: distances,
                    maximumOutputBytes: cap)
            default:
                throw DecodeError.invalidBlockType
            }
        }

        return Data(output)
    }

    // MARK: - Block kinds

    private static func inflateStored(
        from reader: inout BitReader,
        into output: inout [UInt8],
        maximumOutputBytes: Int
    ) throws {
        reader.alignToByte()
        let length = try reader.readUInt16()
        let notLength = try reader.readUInt16()
        guard length ^ 0xFFFF == notLength else {
            throw DecodeError.invalidStoredLength
        }
        guard length <= maximumOutputBytes - output.count else {
            throw DecodeError.outputLimitExceeded
        }
        for _ in 0..<length {
            output.append(try reader.readByte())
        }
    }

    private static func inflateCompressed(
        from reader: inout BitReader,
        into output: inout [UInt8],
        literals: HuffmanTree,
        distances: HuffmanTree,
        maximumOutputBytes: Int
    ) throws {
        while true {
            let symbol = try literals.decode(from: &reader)
            if symbol < 256 {
                guard output.count < maximumOutputBytes else {
                    throw DecodeError.outputLimitExceeded
                }
                output.append(UInt8(truncatingIfNeeded: symbol))
                continue
            }
            if symbol == 256 {
                return  // end of block
            }

            let length = try decodeLength(symbol: symbol, from: &reader)
            let distanceSymbol = try distances.decode(from: &reader)
            let distance = try decodeDistance(symbol: distanceSymbol, from: &reader)
            guard distance <= output.count else {
                throw DecodeError.distanceTooFar
            }
            guard length <= maximumOutputBytes - output.count else {
                throw DecodeError.outputLimitExceeded
            }
            let start = output.count - distance
            for offset in 0..<length {
                output.append(output[start + offset])
            }
        }
    }

    private static func decodeLength(symbol: Int, from reader: inout BitReader) throws -> Int {
        let baseIndex = symbol - 257
        guard baseIndex < Self.lengthBase.count else {
            throw DecodeError.invalidLengthOrDistance
        }
        let extra = Self.lengthExtra[baseIndex]
        return try Self.lengthBase[baseIndex] + reader.readBits(extra)
    }

    private static func decodeDistance(symbol: Int, from reader: inout BitReader) throws -> Int {
        guard symbol < Self.distanceBase.count else {
            throw DecodeError.invalidLengthOrDistance
        }
        let extra = Self.distanceExtra[symbol]
        return try Self.distanceBase[symbol] + reader.readBits(extra)
    }

    // MARK: - Dynamic trees

    /// The order in which the code-length code lengths are transmitted
    /// (RFC 1951 §3.2.7). The sequence is a permutation, not a descending
    /// or ascending run: after `16, 17, 18, 0, 8, 7` it alternates between
    /// the long code lengths and the short ones. Writing it as the "obvious"
    /// `6, 5, 4, 3, 2, 1, 15, 14, 13, 12, 11, 10, 9` tail decodes every
    /// dynamic block into a corrupt alphabet.
    private static let codeLengthOrder = [
        16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
    ]

    private static func readDynamicTrees(from reader: inout BitReader) throws
        -> (literals: HuffmanTree, distances: HuffmanTree)
    {
        let literalCount = try reader.readBits(5) + 257
        let distanceCount = try reader.readBits(5) + 1
        let codeLengthCount = try reader.readBits(4) + 4

        var codeLengths = [Int](repeating: 0, count: 19)
        for index in 0..<codeLengthCount {
            codeLengths[Self.codeLengthOrder[index]] = try reader.readBits(3)
        }
        let codeLengthTree = try HuffmanTree(lengths: codeLengths)

        var lengths = [Int]()
        lengths.reserveCapacity(literalCount + distanceCount)
        while lengths.count < literalCount + distanceCount {
            let symbol = try codeLengthTree.decode(from: &reader)
            switch symbol {
            case 0...15:
                lengths.append(symbol)
            case 16:
                guard let previous = lengths.last else {
                    throw DecodeError.invalidCodeLengths
                }
                let repeatCount = try reader.readBits(2) + 3
                for _ in 0..<repeatCount { lengths.append(previous) }
            case 17:
                let zeroCount = try reader.readBits(3) + 3
                for _ in 0..<zeroCount { lengths.append(0) }
            case 18:
                let zeroCount = try reader.readBits(7) + 11
                for _ in 0..<zeroCount { lengths.append(0) }
            default:
                throw DecodeError.invalidCodeLengths
            }
        }
        guard lengths.count == literalCount + distanceCount else {
            throw DecodeError.invalidCodeLengths
        }

        let literalLengths = Array(lengths[0..<literalCount])
        let distanceLengths = Array(lengths[literalCount...])
        return (
            try HuffmanTree(lengths: literalLengths),
            try HuffmanTree(lengths: distanceLengths)
        )
    }

    // MARK: - Fixed trees (RFC 1951 §3.2.6)

    private static func fixedLiteralTree() -> HuffmanTree {
        var lengths = [Int](repeating: 8, count: 288)
        for symbol in 144...255 { lengths[symbol] = 9 }
        for symbol in 256...279 { lengths[symbol] = 7 }
        // Symbols 286 and 287 have no meaning, but they still occupy the last
        // two eight-bit codes: zeroing them shortens the eight-bit run and
        // shifts every nine-bit code down by four, so any literal in
        // 144...255 decodes as the wrong symbol. Keep the full RFC table and
        // let the length/distance checks reject 286 and 287 if they appear.
        return try! HuffmanTree(lengths: lengths)
    }

    private static func fixedDistanceTree() -> HuffmanTree {
        // All thirty-two five-bit distance codes, as the RFC table defines
        // them; symbols 30 and 31 fall outside `distanceBase` and are
        // rejected when used.
        try! HuffmanTree(lengths: [Int](repeating: 5, count: 32))
    }

    // RFC 1951 §3.2.5 tables for length and distance codes.
    static let lengthBase = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
        35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
    ]
    static let lengthExtra = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
        3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
    ]
    static let distanceBase = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
        257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
        8193, 12289, 16385, 24577,
    ]
    static let distanceExtra = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
    ]
}

/// A canonical Huffman tree built from per-symbol code lengths.
struct HuffmanTree {
    /// Number of codes of each bit length, indexed by length.
    private let counts: [Int]
    /// Symbols ordered by (length, symbol).
    private let symbols: [Int]

    init(lengths: [Int]) throws {
        var counts = [Int](repeating: 0, count: DeflateDecoder.maxBits + 1)
        for length in lengths {
            guard length <= DeflateDecoder.maxBits else {
                throw DeflateDecoder.DecodeError.invalidCodeLengths
            }
            counts[length] += 1
        }
        if lengths.allSatisfy({ $0 == 0 }) {
            // A tree with no codes is legal only for an empty alphabet; the
            // decoder will fail naturally if a symbol is demanded of it.
            self.counts = counts
            self.symbols = []
            return
        }

        // Reject over-subscribed sets; incomplete sets (some codes unused)
        // are tolerated, which real-world streams occasionally produce.
        var left = 1
        for length in 1...DeflateDecoder.maxBits {
            left <<= 1
            left -= counts[length]
            if left < 0 {
                throw DeflateDecoder.DecodeError.invalidCodeLengths
            }
        }

        var offsets = [Int](repeating: 0, count: DeflateDecoder.maxBits + 1)
        for length in 1..<DeflateDecoder.maxBits {
            offsets[length + 1] = offsets[length] + counts[length]
        }

        var symbols = [Int](repeating: 0, count: lengths.count)
        var cursor = offsets
        for (symbol, length) in lengths.enumerated() where length > 0 {
            symbols[cursor[length]] = symbol
            cursor[length] += 1
        }

        self.counts = counts
        self.symbols = symbols
    }

    /// Decodes one symbol, consuming its bits from the reader.
    func decode(from reader: inout BitReader) throws -> Int {
        var code = 0
        var first = 0
        var index = 0
        for length in 1...DeflateDecoder.maxBits {
            code |= try reader.readBits(1)
            let count = counts[length]
            if code - first < count {
                return symbols[index + (code - first)]
            }
            index += count
            first = (first + count) << 1
            code <<= 1
        }
        throw DeflateDecoder.DecodeError.invalidHuffmanCode
    }
}

extension DeflateDecoder {
    static let maxBits = 15
}

/// A little-endian bit reader over a byte buffer.
///
/// Non-Huffman values (block headers, stored lengths, extra bits) arrive
/// least-significant bit first; Huffman symbols arrive most-significant bit
/// first and are assembled by `HuffmanTree.decode`.
struct BitReader {
    private let bytes: [UInt8]
    private var byteIndex: Int
    private var bitBuffer: UInt32
    private var bitCount: Int

    init(_ data: Data) {
        self.bytes = [UInt8](data)
        self.byteIndex = 0
        self.bitBuffer = 0
        self.bitCount = 0
    }

    /// Reads `count` bits (0...16), least-significant bit first.
    mutating func readBits(_ count: Int) throws -> Int {
        guard count >= 0 else { throw DeflateDecoder.DecodeError.truncatedInput }
        if count == 0 { return 0 }
        while bitCount < count {
            guard byteIndex < bytes.count else {
                throw DeflateDecoder.DecodeError.truncatedInput
            }
            bitBuffer |= UInt32(bytes[byteIndex]) << bitCount
            byteIndex += 1
            bitCount += 8
        }
        let mask: UInt32 = count == 32 ? .max : (UInt32(1) << UInt32(count)) - 1
        let value = Int(bitBuffer & mask)
        bitBuffer >>= UInt32(count)
        bitCount -= count
        return value
    }

    /// Reads one whole byte; the stream must be byte-aligned.
    mutating func alignToByte() {
        let drop = bitCount % 8
        bitBuffer >>= UInt32(drop)
        bitCount -= drop
    }

    /// Reads one byte, consuming buffered bits first.
    mutating func readByte() throws -> UInt8 {
        UInt8(truncatingIfNeeded: try readBits(8))
    }

    /// Reads a little-endian 16-bit integer.
    mutating func readUInt16() throws -> Int {
        let low = try readBits(8)
        let high = try readBits(8)
        return low | (high << 8)
    }
}
