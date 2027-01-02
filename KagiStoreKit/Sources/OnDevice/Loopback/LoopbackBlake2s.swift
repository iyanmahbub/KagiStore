//
//  LoopbackBlake2s.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Minimal BLAKE2s, the hash the loopback tunnel's Noise construction is built on.
///
/// CryptoKit has no BLAKE2, and the construction names it explicitly, so a
/// responder that authenticated with SHA-256 would answer nothing. This is the
/// 32-bit BLAKE2 with an optional key, which is all the handshake uses.
enum LoopbackBlake2s {
    private static let iv: [UInt32] = [
        0x6A09_E667, 0xBB67_AE85, 0x3C6E_F372, 0xA54F_F53A,
        0x510E_527F, 0x9B05_688C, 0x1F83_D9AB, 0x5BE0_CD19,
    ]
    private static let sigma: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
        [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
        [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
        [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
        [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
        [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
        [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
        [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
        [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
    ]

    static func hash(_ data: Data, outputLength: Int = 32, key: Data = Data()) -> Data {
        precondition((1...32).contains(outputLength) && key.count <= 32)
        var state = iv
        state[0] ^= 0x0101_0000 ^ (UInt32(key.count) << 8) ^ UInt32(outputLength)
        var input = Data()
        if !key.isEmpty {
            input.append(key)
            input.append(Data(repeating: 0, count: 64 - key.count))
        }
        input.append(data)
        let bytes = [UInt8](input)
        var offset = 0
        var total: UInt64 = 0
        if bytes.isEmpty {
            compress(&state, block: Array(repeating: 0, count: 64), count: 0, last: true)
        } else {
            while offset < bytes.count {
                let count = min(64, bytes.count - offset)
                total += UInt64(count)
                var block = Array(repeating: UInt8(0), count: 64)
                block.replaceSubrange(0..<count, with: bytes[offset..<(offset + count)])
                offset += count
                compress(&state, block: block, count: total, last: offset == bytes.count)
            }
        }
        var digest = Data()
        for word in state {
            var littleEndian = word.littleEndian
            withUnsafeBytes(of: &littleEndian) { digest.append(contentsOf: $0) }
        }
        return digest.prefix(outputLength)
    }

    static func keyedMAC(_ key: Data, message: Data, outputLength: Int) -> Data {
        hash(message, outputLength: outputLength, key: key)
    }

    static func hmac(_ key: Data, message: Data) -> Data {
        let normalized = key.count > 64 ? hash(key) : key
        var innerKey = Data(repeating: 0x36, count: 64)
        var outerKey = Data(repeating: 0x5C, count: 64)
        for index in 0..<normalized.count {
            innerKey[index] ^= normalized[index]
            outerKey[index] ^= normalized[index]
        }
        var inner = innerKey
        inner.append(message)
        var outer = outerKey
        outer.append(hash(inner))
        return hash(outer)
    }

    private static func compress(_ h: inout [UInt32], block: [UInt8], count: UInt64, last: Bool) {
        var m = [UInt32](repeating: 0, count: 16)
        for index in 0..<16 {
            let base = index * 4
            m[index] =
                UInt32(block[base])
                | (UInt32(block[base + 1]) << 8)
                | (UInt32(block[base + 2]) << 16)
                | (UInt32(block[base + 3]) << 24)
        }
        var v = h + iv
        v[12] ^= UInt32(truncatingIfNeeded: count)
        v[13] ^= UInt32(truncatingIfNeeded: count >> 32)
        if last { v[14] = ~v[14] }
        for round in 0..<10 {
            let s = sigma[round]
            mix(&v, 0, 4, 8, 12, m[s[0]], m[s[1]])
            mix(&v, 1, 5, 9, 13, m[s[2]], m[s[3]])
            mix(&v, 2, 6, 10, 14, m[s[4]], m[s[5]])
            mix(&v, 3, 7, 11, 15, m[s[6]], m[s[7]])
            mix(&v, 0, 5, 10, 15, m[s[8]], m[s[9]])
            mix(&v, 1, 6, 11, 12, m[s[10]], m[s[11]])
            mix(&v, 2, 7, 8, 13, m[s[12]], m[s[13]])
            mix(&v, 3, 4, 9, 14, m[s[14]], m[s[15]])
        }
        for index in 0..<8 { h[index] ^= v[index] ^ v[index + 8] }
    }

    private static func mix(
        _ v: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt32, _ y: UInt32
    ) {
        v[a] = v[a] &+ v[b] &+ x
        v[d] = (v[d] ^ v[a]).rotatedRight(16)
        v[c] = v[c] &+ v[d]
        v[b] = (v[b] ^ v[c]).rotatedRight(12)
        v[a] = v[a] &+ v[b] &+ y
        v[d] = (v[d] ^ v[a]).rotatedRight(8)
        v[c] = v[c] &+ v[d]
        v[b] = (v[b] ^ v[c]).rotatedRight(7)
    }
}

private extension UInt32 {
    func rotatedRight(_ amount: UInt32) -> UInt32 {
        (self >> amount) | (self << (32 - amount))
    }
}
