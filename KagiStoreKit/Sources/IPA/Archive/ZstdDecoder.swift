//
//  ZstdDecoder.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A zstd decoder for archive entries.
///
/// Covers what compressed package entries actually contain: skippable
/// frames, raw/RLE/compressed blocks, Huffman literals (with and without
/// an FSE-compressed weight table), and FSE-coded sequences with repeat
/// offsets. The frame's window descriptor is skipped — matches are
/// bounded by the frame itself, which is what entries rely on.
enum ZstdDecoder {
    enum ZstdError: Error, Equatable {
        case malformed(String)
        case outputLimitExceeded
    }

    static func decode(
        _ data: Data,
        maximumOutputBytes: Int? = nil
    ) throws -> Data {
        if let maximumOutputBytes, maximumOutputBytes < 0 {
            throw ZstdError.outputLimitExceeded
        }
        let bytes = [UInt8](data)
        var out = Data()
        var position = 0

        while position + 4 <= bytes.count {
            let magic = readLE32(bytes, position)
            if magic & 0xFFFF_FFF0 == 0x184D2A50 {
                // Skippable frame.
                guard position + 8 <= bytes.count else { break }
                let size = Int(readLE32(bytes, position + 4))
                guard size >= 0, position + 8 + size <= bytes.count else { break }
                position += 8 + size
                continue
            }
            guard magic == 0xFD2FB528 else {
                throw ZstdError.malformed("bad zstd magic")
            }
            position += 4
            guard position < bytes.count else {
                throw ZstdError.malformed("truncated zstd frame")
            }
            let frameHeader = bytes[position]
            position += 1
            let fcsFlag = frameHeader >> 6
            let single = (frameHeader >> 5) & 1
            let checksum = (frameHeader >> 2) & 1
            let dictionaryID = frameHeader & 3
            if single == 0 {
                guard position < bytes.count else {
                    throw ZstdError.malformed("truncated zstd frame")
                }
                position += 1  // window descriptor
            }
            let didSizes = [0, 1, 2, 4]
            position += didSizes[Int(dictionaryID)]
            let fcsSize =
                fcsFlag == 0
                ? (single == 1 ? 1 : 0)
                : fcsFlag == 1 ? 2 : fcsFlag == 2 ? 4 : 8
            position += fcsSize
            guard position <= bytes.count else {
                throw ZstdError.malformed("truncated zstd frame")
            }

            var context = SequenceContext()
            let frameStart = out.count
            while true {
                guard position + 3 <= bytes.count else {
                    throw ZstdError.malformed("truncated zstd block")
                }
                // Exactly the three bytes the guard above covers: readLE32 reads
                // four, so a block header flush against the end of the frame
                // would trap instead of throwing.
                let blockHeader =
                    Int(bytes[position]) | (Int(bytes[position + 1]) << 8)
                    | (Int(bytes[position + 2]) << 16)
                position += 3
                let isLast = blockHeader & 1
                let type = (blockHeader >> 1) & 3
                let blockSize = blockHeader >> 3

                switch type {
                case 0:
                    guard position + blockSize <= bytes.count else {
                        throw ZstdError.malformed("truncated zstd block")
                    }
                    try ensureCapacity(
                        adding: blockSize, to: out,
                        maximum: maximumOutputBytes)
                    out.append(contentsOf: bytes[position..<(position + blockSize)])
                    position += blockSize
                case 1:
                    guard position < bytes.count else {
                        throw ZstdError.malformed("truncated zstd block")
                    }
                    try ensureCapacity(
                        adding: blockSize, to: out,
                        maximum: maximumOutputBytes)
                    out.append(
                        contentsOf: repeatElement(
                            bytes[position],
                            count: blockSize))
                    position += 1
                case 2:
                    guard position + blockSize <= bytes.count else {
                        throw ZstdError.malformed("truncated zstd block")
                    }
                    try decodeBlock(
                        &context,
                        bytes: Array(bytes[position..<(position + blockSize)]),
                        out: &out, frameStart: frameStart,
                        maximumOutputBytes: maximumOutputBytes)
                    position += blockSize
                default:
                    throw ZstdError.malformed("bad zstd block type")
                }
                if isLast != 0 { break }
            }
            if checksum != 0 {
                position += 4
                guard position <= bytes.count else {
                    throw ZstdError.malformed("truncated zstd checksum")
                }
            }
        }
        return out
    }

    // MARK: - Frame decoding

    private static func ensureCapacity(
        adding count: Int, to output: Data,
        maximum: Int?
    ) throws {
        guard count >= 0 else { throw ZstdError.outputLimitExceeded }
        guard let maximum else { return }
        guard output.count <= maximum,
            count <= maximum - output.count
        else {
            throw ZstdError.outputLimitExceeded
        }
    }

    private struct SequenceContext {
        var huffman = HuffmanTable()
        var huffmanReady = false
        var lengthTable = FSETable()
        var lengthReady = false
        var offsetTable = FSETable()
        var offsetReady = false
        var matchTable = FSETable()
        var matchReady = false
        var repeatOffsets = [1, 4, 8]
    }

    private static func decodeBlock(
        _ context: inout SequenceContext,
        bytes p: [UInt8], out: inout Data,
        frameStart: Int,
        maximumOutputBytes: Int?
    ) throws {
        guard !p.isEmpty else {
            throw ZstdError.malformed("empty zstd block")
        }
        let literalType = p[0] & 3
        let sizeFlag = (p[0] >> 2) & 3
        var rawSize: Int
        var compressedSize = 0
        var headerLength: Int
        var streams = 1

        if literalType <= 1 {
            if sizeFlag & 1 == 0 {
                rawSize = Int(p[0] >> 3)
                headerLength = 1
            } else if sizeFlag == 1 {
                guard p.count >= 2 else { throw ZstdError.malformed("bad block header") }
                rawSize = Int(p[0] >> 4) | (Int(p[1]) << 4)
                headerLength = 2
            } else {
                guard p.count >= 3 else { throw ZstdError.malformed("bad block header") }
                rawSize = Int(p[0] >> 4) | (Int(p[1]) << 4) | (Int(p[2]) << 12)
                headerLength = 3
            }
        } else {
            guard p.count >= 3 else { throw ZstdError.malformed("bad block header") }
            if sizeFlag <= 1 {
                streams = sizeFlag == 0 ? 1 : 4
                let value = UInt32(p[0]) | (UInt32(p[1]) << 8) | (UInt32(p[2]) << 16)
                rawSize = Int((value >> 4) & 0x3FF)
                compressedSize = Int((value >> 14) & 0x3FF)
                headerLength = 3
            } else if sizeFlag == 2 {
                guard p.count >= 4 else { throw ZstdError.malformed("bad block header") }
                streams = 4
                let value =
                    UInt32(p[0]) | (UInt32(p[1]) << 8)
                    | (UInt32(p[2]) << 16) | (UInt32(p[3]) << 24)
                rawSize = Int((value >> 4) & 0x3FFF)
                compressedSize = Int((value >> 18) & 0x3FFF)
                headerLength = 4
            } else {
                guard p.count >= 5 else { throw ZstdError.malformed("bad block header") }
                streams = 4
                let value =
                    UInt64(p[0]) | (UInt64(p[1]) << 8)
                    | (UInt64(p[2]) << 16) | (UInt64(p[3]) << 24)
                    | (UInt64(p[4]) << 32)
                rawSize = Int((value >> 4) & 0x3_FFFF)
                compressedSize = Int((value >> 22) & 0x3_FFFF)
                headerLength = 5
            }
        }

        try ensureCapacity(
            adding: rawSize, to: out,
            maximum: maximumOutputBytes)
        var literals: [UInt8]
        var position = headerLength
        if literalType == 0 {
            guard position + rawSize <= p.count else {
                throw ZstdError.malformed("truncated literals")
            }
            literals = Array(p[position..<(position + rawSize)])
            position += rawSize
        } else if literalType == 1 {
            guard position < p.count else {
                throw ZstdError.malformed("truncated literals")
            }
            literals = [UInt8](repeating: p[position], count: rawSize)
            position += 1
        } else {
            guard position + compressedSize <= p.count else {
                throw ZstdError.malformed("truncated literals")
            }
            var cursor = position
            var remaining = compressedSize
            if literalType == 2 {
                let used = try readHuffmanTable(
                    &context.huffman,
                    bytes: Array(p[cursor..<(cursor + remaining)]))
                context.huffmanReady = true
                cursor += used
                remaining -= used
            } else if !context.huffmanReady {
                throw ZstdError.malformed("missing Huffman table")
            }
            let section = Array(p[cursor..<(cursor + remaining)])
            literals = [UInt8](repeating: 0, count: rawSize)
            if streams == 1 {
                try huffmanStream(
                    context.huffman, bytes: section,
                    out: &literals, count: rawSize)
            } else {
                guard section.count >= 6 else {
                    throw ZstdError.malformed("bad literal streams")
                }
                let s1 = Int(section[0]) | (Int(section[1]) << 8)
                let s2 = Int(section[2]) | (Int(section[3]) << 8)
                let s3 = Int(section[4]) | (Int(section[5]) << 8)
                guard 6 + s1 + s2 + s3 <= section.count else {
                    throw ZstdError.malformed("bad literal streams")
                }
                let segment = (rawSize + 3) / 4
                guard segment * 3 <= rawSize else {
                    throw ZstdError.malformed("literal streams exceed the literal buffer")
                }
                let base = 6
                try huffmanStream(
                    context.huffman,
                    bytes: Array(section[base..<(base + s1)]),
                    out: &literals, count: segment, at: 0)
                try huffmanStream(
                    context.huffman,
                    bytes: Array(section[(base + s1)..<(base + s1 + s2)]),
                    out: &literals, count: segment, at: segment)
                try huffmanStream(
                    context.huffman,
                    bytes: Array(section[(base + s1 + s2)..<(base + s1 + s2 + s3)]),
                    out: &literals, count: segment, at: segment * 2)
                try huffmanStream(
                    context.huffman,
                    bytes: Array(section[(base + s1 + s2 + s3)...]),
                    out: &literals, count: rawSize - 3 * segment,
                    at: segment * 3)
            }
            position += compressedSize
        }

        if position >= p.count {
            guard position == p.count else {
                throw ZstdError.malformed("trailing block bytes")
            }
            out.append(contentsOf: literals)
            return
        }

        // Sequence section.
        let countByte = p[position]
        var sequenceCount: Int
        if countByte == 0 {
            sequenceCount = 0
            position += 1
        } else if countByte < 128 {
            sequenceCount = Int(countByte)
            position += 1
        } else if countByte < 255 {
            guard position + 2 <= p.count else {
                throw ZstdError.malformed("truncated sequence count")
            }
            sequenceCount = (Int(countByte) - 128) << 8 | Int(p[position + 1])
            position += 2
        } else {
            guard position + 3 <= p.count else {
                throw ZstdError.malformed("truncated sequence count")
            }
            sequenceCount = Int(p[position + 1]) + (Int(p[position + 2]) << 8) + 0x7F00
            position += 3
        }
        if sequenceCount == 0 {
            out.append(contentsOf: literals)
            return
        }

        guard position < p.count else {
            throw ZstdError.malformed("truncated sequence modes")
        }
        let modes = p[position]
        position += 1

        var used = 0
        try readSequenceTable(
            &context.lengthTable, ready: &context.lengthReady,
            mode: Int(modes >> 6), bytes: Array(p[position...]),
            defaults: lengthDefault, defaultCount: 36,
            defaultLog: 6, maxSymbol: 35, maxLog: 9, used: &used)
        position += used
        try readSequenceTable(
            &context.offsetTable, ready: &context.offsetReady,
            mode: Int((modes >> 4) & 3), bytes: Array(p[position...]),
            defaults: offsetDefault, defaultCount: 29,
            defaultLog: 5, maxSymbol: 31, maxLog: 8, used: &used)
        position += used
        try readSequenceTable(
            &context.matchTable, ready: &context.matchReady,
            mode: Int((modes >> 2) & 3), bytes: Array(p[position...]),
            defaults: matchDefault, defaultCount: 53,
            defaultLog: 6, maxSymbol: 52, maxLog: 9, used: &used)
        position += used

        guard position < p.count else {
            throw ZstdError.malformed("truncated sequences")
        }
        guard var reader = BackwardReader(bytes: Array(p[position...])) else {
            throw ZstdError.malformed("empty sequence bitstream")
        }
        var lengthState = Int(reader.read(context.lengthTable.log))
        var offsetState = Int(reader.read(context.offsetTable.log))
        var matchState = Int(reader.read(context.matchTable.log))

        var literalPosition = 0
        for index in 0..<sequenceCount {
            guard lengthState < context.lengthTable.symbols.count,
                offsetState < context.offsetTable.symbols.count,
                matchState < context.matchTable.symbols.count
            else {
                throw ZstdError.malformed("bad sequence state")
            }
            let lengthCode = Int(context.lengthTable.symbols[lengthState])
            let offsetCode = Int(context.offsetTable.symbols[offsetState])
            let matchCode = Int(context.matchTable.symbols[matchState])
            guard lengthCode <= 35, matchCode <= 52, offsetCode <= 31 else {
                throw ZstdError.malformed("bad sequence symbol")
            }
            let offsetValue =
                (UInt64(1) << offsetCode)
                + reader.read(offsetCode)
            let matchLength =
                UInt64(matchBases[matchCode])
                + reader.read(Int(matchBits[matchCode]))
            let literalLength =
                UInt64(lengthBases[lengthCode])
                + reader.read(Int(lengthBits[lengthCode]))

            var offset: UInt64
            if offsetValue > 3 {
                offset = offsetValue - 3
                context.repeatOffsets[2] = context.repeatOffsets[1]
                context.repeatOffsets[1] = context.repeatOffsets[0]
                context.repeatOffsets[0] = Int(offset)
            } else {
                var which = Int(offsetValue) - 1
                if literalLength == 0 { which += 1 }
                if which == 0 {
                    offset = UInt64(context.repeatOffsets[0])
                } else {
                    if which == 3 {
                        offset = UInt64(context.repeatOffsets[0]) - 1
                    } else {
                        offset = UInt64(context.repeatOffsets[which])
                    }
                    if which > 1 {
                        context.repeatOffsets[2] = context.repeatOffsets[1]
                    }
                    context.repeatOffsets[1] = context.repeatOffsets[0]
                    context.repeatOffsets[0] = Int(offset)
                }
            }

            let literalCount = Int(literalLength)
            guard literalPosition + literalCount <= literals.count else {
                throw ZstdError.malformed("literal overrun")
            }
            try ensureCapacity(
                adding: literalCount, to: out,
                maximum: maximumOutputBytes)
            out.append(contentsOf: literals[literalPosition..<(literalPosition + literalCount)])
            literalPosition += literalCount

            guard offset > 0, UInt64(out.count - frameStart) >= offset else {
                throw ZstdError.malformed("match outside frame")
            }
            let matchCount = Int(matchLength)
            guard matchCount >= 0 else {
                throw ZstdError.malformed("bad match length")
            }
            try ensureCapacity(
                adding: matchCount, to: out,
                maximum: maximumOutputBytes)
            let source = out.count - Int(offset)
            guard source >= 0, source < out.count else {
                throw ZstdError.malformed("match outside frame")
            }
            for step in 0..<matchCount {
                out.append(out[source + step])
            }

            if index + 1 < sequenceCount {
                lengthState =
                    Int(context.lengthTable.bases[lengthState])
                    + Int(reader.read(Int(context.lengthTable.bits[lengthState])))
                matchState =
                    Int(context.matchTable.bases[matchState])
                    + Int(reader.read(Int(context.matchTable.bits[matchState])))
                offsetState =
                    Int(context.offsetTable.bases[offsetState])
                    + Int(reader.read(Int(context.offsetTable.bits[offsetState])))
            }
        }
        guard literalPosition <= literals.count else {
            throw ZstdError.malformed("literal overrun")
        }
        try ensureCapacity(
            adding: literals.count - literalPosition, to: out,
            maximum: maximumOutputBytes)
        out.append(contentsOf: literals[literalPosition...])
    }

    // MARK: - Huffman literals

    private struct HuffmanTable {
        var symbols = [UInt8](repeating: 0, count: 1 << 11)
        var bits = [UInt8](repeating: 0, count: 1 << 11)
        var log = 0
    }

    private static func readHuffmanTable(
        _ table: inout HuffmanTable,
        bytes p: [UInt8]
    ) throws -> Int {
        guard !p.isEmpty else { throw ZstdError.malformed("bad Huffman table") }
        let header = p[0]
        var weights = [UInt8]()

        if header >= 128 {
            let count = Int(header) - 127
            let packedBytes = (count + 1) / 2
            guard 1 + packedBytes <= p.count else {
                throw ZstdError.malformed("bad Huffman table")
            }
            for index in 0..<count {
                let byte = p[1 + index / 2]
                weights.append(index & 1 == 0 ? byte >> 4 : byte & 0x0F)
            }
        } else {
            let fseBytes = Int(header)
            guard 1 + fseBytes <= p.count else {
                throw ZstdError.malformed("bad Huffman table")
            }
            var tableStorage = FSETable()
            var used = 0
            try fseReadDescription(
                Array(p[1..<(1 + fseBytes)]),
                maxSymbol: 255, maxLog: 6,
                table: &tableStorage, used: &used)
            guard used <= fseBytes else {
                throw ZstdError.malformed("bad Huffman table")
            }
            guard var reader = BackwardReader(bytes: Array(p[(1 + used)..<(1 + fseBytes)])) else {
                throw ZstdError.malformed("bad Huffman weights")
            }
            var s1 = Int(reader.read(tableStorage.log))
            var s2 = Int(reader.read(tableStorage.log))
            while weights.count < 255 {
                guard s1 < tableStorage.symbols.count,
                    s2 < tableStorage.symbols.count
                else {
                    throw ZstdError.malformed("bad Huffman weights")
                }
                weights.append(tableStorage.symbols[s1])
                s1 = Int(tableStorage.bases[s1]) + Int(reader.read(Int(tableStorage.bits[s1])))
                if reader.bit < 0 {
                    weights.append(tableStorage.symbols[s2])
                    break
                }
                if weights.count >= 255 { break }
                weights.append(tableStorage.symbols[s2])
                s2 = Int(tableStorage.bases[s2]) + Int(reader.read(Int(tableStorage.bits[s2])))
                if reader.bit < 0 {
                    weights.append(tableStorage.symbols[s1])
                    break
                }
            }
        }
        try buildHuffman(&table, weights: weights)
        return header >= 128
            ? 1 + (Int(header) - 127 + 1) / 2
            : 1 + Int(header)
    }

    private static func buildHuffman(
        _ table: inout HuffmanTable,
        weights w: [UInt8]
    ) throws {
        var sum: UInt32 = 0
        for weight in w where weight > 0 {
            sum &+= 1 << (weight - 1)
        }
        guard sum > 0 else { throw ZstdError.malformed("empty Huffman table") }
        let log = 32 - sum.leadingZeroBitCount
        let total: UInt32 = 1 << log
        let rest = total - sum
        guard rest == 0 || (rest & (rest - 1)) == 0 else {
            throw ZstdError.malformed("bad Huffman weights")
        }
        let lastWeight = rest == 0 ? 0 : (31 - rest.leadingZeroBitCount) + 1
        guard log <= 11 else { throw ZstdError.malformed("Huffman table too deep") }

        var allWeights = w
        allWeights.append(UInt8(lastWeight))
        let symbolCount = allWeights.count

        table.log = log
        var rank = [UInt32](repeating: 0, count: 16)
        for index in 0..<symbolCount {
            let weight = Int(allWeights[index])
            guard weight < rank.count else {
                throw ZstdError.malformed("bad Huffman weight")
            }
            rank[weight] += 1
        }
        var start = [UInt32](repeating: 0, count: 16)
        var accumulated: UInt32 = 0
        for weight in 1...log {
            start[weight] = accumulated
            accumulated &+= rank[weight] << (weight - 1)
        }
        for index in 0..<symbolCount {
            let weight = Int(allWeights[index])
            guard weight > 0 else { continue }
            let length: UInt32 = 1 << (weight - 1)
            let slot = Int(start[weight])
            guard slot + Int(length) <= table.symbols.count else {
                throw ZstdError.malformed("Huffman table overflow")
            }
            for step in 0..<Int(length) {
                table.symbols[slot + step] = UInt8(index)
                table.bits[slot + step] = UInt8(log + 1 - weight)
            }
            start[weight] += length
        }
    }

    private static func huffmanStream(
        _ table: HuffmanTable, bytes p: [UInt8],
        out: inout [UInt8], count: Int,
        at offset: Int = 0
    ) throws {
        guard offset >= 0, count >= 0, offset + count <= out.count else {
            throw ZstdError.malformed("Huffman stream exceeds the literal buffer")
        }
        guard var reader = BackwardReader(bytes: p) else {
            throw ZstdError.malformed("bad Huffman stream")
        }
        var state = Int(reader.read(table.log))
        let mask = (1 << table.log) - 1
        for index in 0..<count {
            guard state >= 0, state < table.symbols.count else {
                throw ZstdError.malformed("bad Huffman state")
            }
            out[offset + index] = table.symbols[state]
            let bits = Int(table.bits[state])
            state = ((state << bits) + Int(reader.read(bits))) & mask
        }
    }

    // MARK: - FSE tables

    private struct FSETable {
        var symbols: [UInt8] = []
        var bits: [UInt8] = []
        var bases: [UInt16] = []
        var log = 0
        var size = 0
    }

    private static func fseBuild(
        _ table: inout FSETable, normal: [Int16],
        symbolCount: Int, log: Int
    ) throws {
        let size = 1 << log
        table.log = log
        table.size = size
        table.symbols = [UInt8](repeating: 0, count: size)
        table.bits = [UInt8](repeating: 0, count: size)
        table.bases = [UInt16](repeating: 0, count: size)

        var next = [UInt16](repeating: 0, count: symbolCount)
        var high = size - 1
        for symbol in 0..<symbolCount {
            if normal[symbol] == -1 {
                guard high >= 0 else {
                    throw ZstdError.malformed("bad FSE table")
                }
                table.symbols[high] = UInt8(symbol)
                high -= 1
                next[symbol] = 1
            } else {
                next[symbol] = UInt16(normal[symbol])
            }
        }
        let step = (size >> 1) + (size >> 3) + 3
        let mask = size - 1
        var position = 0
        for symbol in 0..<symbolCount {
            // C's signed loop: a negative count iterates zero times.
            for _ in 0..<max(Int(normal[symbol]), 0) {
                table.symbols[position] = UInt8(symbol)
                repeat {
                    position = (position + step) & mask
                } while position > high
            }
        }
        guard position == 0 else {
            throw ZstdError.malformed("bad FSE table")
        }
        for index in 0..<size {
            let symbol = Int(table.symbols[index])
            guard symbol < next.count else {
                throw ZstdError.malformed("bad FSE table")
            }
            let ns = next[symbol]
            next[symbol] &+= 1
            guard ns > 0 else { throw ZstdError.malformed("bad FSE table") }
            let highBit = 31 - UInt32(ns).leadingZeroBitCount
            table.bits[index] = UInt8(log - highBit)
            table.bases[index] = UInt16((Int(ns) << (log - highBit)) - size)
        }
    }

    private static func fseReadDescription(
        _ p: [UInt8], maxSymbol: Int,
        maxLog: Int, table: inout FSETable,
        used: inout Int
    ) throws {
        guard !p.isEmpty else { throw ZstdError.malformed("bad FSE description") }
        let log = Int(p[0] & 0x0F) + 5
        guard log <= maxLog else { throw ZstdError.malformed("bad FSE log") }

        var normal = [Int16](repeating: 0, count: 256)
        var remaining = (1 << log) + 1
        var threshold = 1 << log
        var bitCount = log + 1
        var bitPosition = 4
        var symbol = 0

        func readBits(_ count: Int) -> UInt32 {
            var value: UInt32 = 0
            for bit in 0..<count {
                let position = bitPosition + bit
                if (position >> 3) < p.count {
                    value |= UInt32((p[position >> 3] >> (position & 7)) & 1) << bit
                }
            }
            return value
        }

        while remaining > 1 && symbol <= maxSymbol {
            let value = readBits(32)
            let maximum = (2 * threshold - 1) - remaining
            var count: Int
            if Int(value & UInt32(threshold - 1)) < maximum {
                count = Int(value & UInt32(threshold - 1))
                bitCount -= 1
                bitPosition += bitCount
            } else {
                count = Int(value & UInt32(2 * threshold - 1))
                if count >= threshold { count -= maximum }
                bitPosition += bitCount
            }
            count -= 1
            remaining -= abs(count)
            normal[symbol] = Int16(count)
            symbol += 1
            if count == 0 {
                while true {
                    let repeatCount = Int(readBits(2)) & 3
                    bitPosition += 2
                    var extra = 0
                    while extra < repeatCount && symbol <= maxSymbol {
                        normal[symbol] = 0
                        symbol += 1
                        extra += 1
                    }
                    if repeatCount != 3 { break }
                }
            }
            while remaining < threshold {
                bitCount -= 1
                threshold >>= 1
            }
        }
        guard remaining == 1 else { throw ZstdError.malformed("bad FSE description") }
        used = (bitPosition + 7) >> 3
        guard used <= p.count else { throw ZstdError.malformed("bad FSE description") }
        try fseBuild(
            &table, normal: Array(normal.prefix(symbol)),
            symbolCount: symbol, log: log)
    }

    // MARK: - Sequence tables

    private static func readSequenceTable(
        _ table: inout FSETable,
        ready: inout Bool, mode: Int,
        bytes p: [UInt8],
        defaults: [Int16], defaultCount: Int,
        defaultLog: Int, maxSymbol: Int,
        maxLog: Int, used: inout Int
    ) throws {
        used = 0
        switch mode {
        case 0:
            ready = true
            try fseBuild(
                &table, normal: defaults, symbolCount: defaultCount,
                log: defaultLog)
        case 1:
            guard !p.isEmpty else { throw ZstdError.malformed("bad sequence table") }
            table.log = 0
            table.size = 1
            table.symbols = [p[0]]
            table.bits = [0]
            table.bases = [0]
            used = 1
            ready = true
        case 2:
            ready = true
            try fseReadDescription(
                p, maxSymbol: maxSymbol, maxLog: maxLog,
                table: &table, used: &used)
        default:
            guard ready else { throw ZstdError.malformed("missing sequence table") }
        }
    }

    // MARK: - Backward bit reader

    private struct BackwardReader {
        let bytes: [UInt8]
        var bit: Int64

        init?(bytes: [UInt8]) {
            guard let last = bytes.last, last != 0 else { return nil }
            var high = 7
            while last & (1 << high) == 0 { high -= 1 }
            self.bytes = bytes
            self.bit = Int64(bytes.count - 1) * 8 + Int64(high)
        }

        mutating func read(_ count: Int) -> UInt64 {
            guard count > 0 else { return 0 }
            var value: UInt64 = 0
            for _ in 0..<count {
                bit -= 1
                var bitValue = 0
                if bit >= 0 {
                    bitValue = Int((bytes[Int(bit >> 3)] >> (bit & 7)) & 1)
                }
                value = (value << 1) | UInt64(bitValue)
            }
            return value
        }
    }

    // MARK: - Tables

    private static let lengthDefault: [Int16] = [
        4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2,
        2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1,
    ]
    private static let matchDefault: [Int16] = [
        1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1,
    ]
    private static let offsetDefault: [Int16] = [
        1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, -1, -1, -1, -1, -1,
    ]

    private static let lengthBases: [UInt32] = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18,
        20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096,
        8192, 16384, 32768, 65536,
    ]
    private static let lengthBits: [UInt8] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2,
        3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
    ]
    private static let matchBases: [UInt32] = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20,
        21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 37,
        39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051,
        4099, 8195, 16387, 32771, 65539,
    ]
    private static let matchBits: [UInt8] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 4,
        5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
    ]

    private static func readLE32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(bytes[at]) | (UInt32(bytes[at + 1]) << 8)
            | (UInt32(bytes[at + 2]) << 16) | (UInt32(bytes[at + 3]) << 24)
    }
}
