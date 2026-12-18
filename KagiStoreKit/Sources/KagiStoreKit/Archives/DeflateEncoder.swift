import Foundation

/// A minimal raw DEFLATE compressor used when KagiStore repackages archives.
///
/// The encoder emits literal-only blocks with the fixed Huffman alphabet:
/// every input byte becomes a literal symbol and the block ends with the
/// end-of-block symbol. That produces a valid deflate stream for any input,
/// compresses text-heavy entries (plists, entitlements, profiles) well, and
/// leaves incompressible entries to be stored uncompressed by
/// `ZipArchiveWriter`, which compares sizes and picks the smaller encoding.
public enum DeflateEncoder {
    /// Compresses `input` into a raw deflate stream.
    public static func compress(_ input: Data) -> Data {
        var writer = BitWriter()
        writer.reserveCapacity(input.count)
        writer.writeBits(1, count: 1) // BFINAL
        writer.writeBits(1, count: 2) // BTYPE = fixed Huffman
        for byte in input {
            writeFixedSymbol(Int(byte), to: &writer)
        }
        writeFixedSymbol(256, to: &writer) // end of block
        return writer.finalize()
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
