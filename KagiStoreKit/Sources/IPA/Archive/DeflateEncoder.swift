//
//  DeflateEncoder.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A minimal raw DEFLATE compressor used when KagiStore repackages archives.
///
/// The encoder emits fixed-Huffman blocks with greedy LZ77 matching: short
/// runs stay literal, repetitive content collapses into length/distance
/// pairs, and the block ends with the end-of-block symbol. That produces a
/// valid deflate stream for any input, compresses text-heavy entries
/// (plists, entitlements, profiles) well, and leaves incompressible entries
/// to be stored uncompressed by `ZipArchiveWriter`, which compares sizes
/// and picks the smaller encoding.
public enum DeflateEncoder {
    private static let lengthBase = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43,
        51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
    ]
    private static let lengthExtra = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3,
        3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
    ]
    private static let distanceBase = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257,
        385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289,
        16385, 24577,
    ]
    private static let distanceExtra = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7,
        8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
    ]

    /// Compresses `input` into a raw deflate stream.
    public static func compress(_ input: Data) -> Data {
        let bytes = [UInt8](input)
        var writer = BitWriter()
        writer.reserveCapacity(input.count)
        writer.writeBits(1, count: 1)  // BFINAL
        writer.writeBits(1, count: 2)  // BTYPE = fixed Huffman

        // Hash-chain matcher over a 32 KB window: `previous` is a ring
        // indexed by position & 0x7FFF (zlib's layout), so memory stays
        // constant and out-of-window candidates are dropped by the
        // distance check.
        var heads = [Int](repeating: -1, count: 1 << 15)
        var previous = [Int](repeating: -1, count: 1 << 15)
        func hash(at index: Int) -> Int {
            (Int(bytes[index]) << 10 ^ Int(bytes[index + 1]) << 5
                ^ Int(bytes[index + 2])) & 0x7FFF
        }

        var pending: [UInt8] = []
        var index = 0
        while index + 2 < bytes.count {
            let slot = hash(at: index)
            var candidate = heads[slot]
            var bestLength = 0
            var bestDistance = 0
            var depth = 0
            while candidate >= 0, depth < 32 {
                let distance = index - candidate
                if distance <= 0 || distance > 32_768 { break }
                var length = 0
                let limit = min(bytes.count - index, 258)
                while length < limit, bytes[candidate + length] == bytes[index + length] {
                    length += 1
                }
                if length > bestLength {
                    bestLength = length
                    bestDistance = distance
                    if length >= limit { break }
                }
                candidate = previous[candidate & 0x7FFF]
                depth += 1
            }

            previous[index & 0x7FFF] = heads[slot]
            heads[slot] = index

            if bestLength >= 3 {
                for byte in pending { writeFixedSymbol(Int(byte), to: &writer) }
                pending.removeAll(keepingCapacity: true)
                writeMatch(length: bestLength, distance: bestDistance, to: &writer)
                // Index the interior positions so later runs can chain to
                // them as well.
                for step in 1..<bestLength where index + step + 2 < bytes.count {
                    let interior = index + step
                    let interiorSlot = hash(at: interior)
                    previous[interior & 0x7FFF] = heads[interiorSlot]
                    heads[interiorSlot] = interior
                }
                index += bestLength
            } else {
                pending.append(bytes[index])
                index += 1
            }
        }
        while index < bytes.count {
            pending.append(bytes[index])
            index += 1
        }
        for byte in pending { writeFixedSymbol(Int(byte), to: &writer) }
        writeFixedSymbol(256, to: &writer)  // end of block
        return writer.finalize()
    }

    /// Emits one length/distance pair with the fixed-Huffman length
    /// alphabet and the fixed 5-bit distance codes (RFC 1951 §3.2.6).
    private static func writeMatch(
        length: Int, distance: Int,
        to writer: inout BitWriter
    ) {
        var lengthCode = lengthBase.count - 1
        for candidate in 0..<lengthBase.count
        where lengthBase[candidate] > length {
            lengthCode = candidate - 1
            break
        }
        writeFixedSymbol(257 + lengthCode, to: &writer)
        writer.writeBits(
            length - lengthBase[lengthCode],
            count: lengthExtra[lengthCode])

        var distanceCode = distanceBase.count - 1
        for candidate in 0..<distanceBase.count
        where distanceBase[candidate] > distance {
            distanceCode = candidate - 1
            break
        }
        writer.writeCode(distanceCode, count: 5)
        writer.writeBits(
            distance - distanceBase[distanceCode],
            count: distanceExtra[distanceCode])
    }

    /// Writes one symbol of the fixed literal/length alphabet. Huffman codes
    /// travel most-significant bit first (RFC 1951 §3.2.2), which is the
    /// reverse of how ordinary values pack — `writeCode` handles that.
    private static func writeFixedSymbol(_ symbol: Int, to writer: inout BitWriter) {
        switch symbol {
        case 0...143:
            writer.writeCode(symbol + 0x30, count: 8)
        case 144...255:
            writer.writeCode(symbol + 0x100, count: 9)
        case 256...279:
            writer.writeCode(symbol - 256, count: 7)
        default:
            writer.writeCode(symbol - 280 + 0xC0, count: 8)
        }
    }
}

/// Packs bits into bytes, least-significant bit first.
struct BitWriter {
    private var bytes: [UInt8] = []
    private var bitBuffer: UInt32 = 0
    private var bitCount = 0

    init() {}

    mutating func reserveCapacity(_ count: Int) {
        bytes.reserveCapacity(count / 2 + 16)
    }

    /// Appends `count` bits of `value`, least-significant bit first — used
    /// for block headers and other non-Huffman values.
    mutating func writeBits(_ value: Int, count: Int) {
        guard count > 0 else { return }
        var remaining = count
        var source = UInt32(truncatingIfNeeded: value)
        while remaining > 0 {
            let take = min(8 - bitCount, remaining)
            let mask: UInt32 = take >= 32 ? .max : (UInt32(1) << UInt32(take)) - 1
            bitBuffer |= (source & mask) << UInt32(bitCount)
            bitCount += take
            source >>= UInt32(take)
            remaining -= take
            if bitCount == 8 {
                bytes.append(UInt8(truncatingIfNeeded: bitBuffer))
                bitBuffer = 0
                bitCount = 0
            }
        }
    }

    /// Appends a Huffman code, most-significant bit first — the wire order
    /// `BitReader` and `HuffmanTree.decode` expect.
    mutating func writeCode(_ code: Int, count: Int) {
        guard count > 0 else { return }
        for bit in stride(from: count - 1, through: 0, by: -1) {
            writeBits((code >> bit) & 1, count: 1)
        }
    }

    /// Flushes any partial byte with zero padding and returns the buffer.
    mutating func finalize() -> Data {
        if bitCount > 0 {
            bytes.append(UInt8(truncatingIfNeeded: bitBuffer))
            bitBuffer = 0
            bitCount = 0
        }
        return Data(bytes)
    }
}
