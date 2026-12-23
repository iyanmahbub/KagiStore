//
//  SHA256.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A self-contained SHA-256 implementation (FIPS 180-4) used for archive
/// digests, download verification, and code directory hashing.
///
/// The implementation is plain Swift on purpose: it works on every platform
/// the package supports, needs no crypto import, and is verified against the
/// standard test vectors in the test suite.
public struct SHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    private var h: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]

    private var buffer = [UInt8]()
    private var totalBytes: UInt64 = 0

    public init() {}

    /// Hashes a byte collection in one shot.
    public static func hash<D: Sequence>(_ bytes: D) -> Data where D.Element == UInt8 {
        var hasher = SHA256()
        for byte in bytes {
            hasher.process(byte)
        }
        return hasher.finalize()
    }

    /// Hashes a string as UTF-8 bytes.
    public static func hash(_ string: String) -> Data {
        hash(Array(string.utf8))
    }

    /// Feeds one byte into the streaming hasher.
    public mutating func process(_ byte: UInt8) {
        buffer.append(byte)
        totalBytes &+= 1
        if buffer.count == 64 {
            compress(buffer)
            buffer.removeAll(keepingCapacity: true)
        }
    }

    /// Feeds a block of bytes into the streaming hasher.
    public mutating func process<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        for byte in bytes {
            process(byte)
        }
    }

    /// Completes the hash and returns the 32-byte digest.
    ///
    /// Padding bytes are appended outside the counted message so the length
    /// suffix always reflects the original input, then the final block is
    /// compressed and the hasher resets for reuse.
    public mutating func finalize() -> Data {
        let bitLength = totalBytes &* 8
        appendPadding(0x80)
        while buffer.count != 56 {
            appendPadding(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            buffer.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
        }
        compress(buffer)
        buffer.removeAll(keepingCapacity: true)

        var digest = Data(capacity: 32)
        for word in h {
            digest.append(UInt8(truncatingIfNeeded: word >> 24))
            digest.append(UInt8(truncatingIfNeeded: word >> 16))
            digest.append(UInt8(truncatingIfNeeded: word >> 8))
            digest.append(UInt8(truncatingIfNeeded: word))
        }
        h = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
        ]
        totalBytes = 0
        return digest
    }

    /// Appends one padding byte, compressing silently once a block fills so
    /// padding never contributes to the message length.
    private mutating func appendPadding(_ byte: UInt8) {
        buffer.append(byte)
        if buffer.count == 64 {
            compress(buffer)
            buffer.removeAll(keepingCapacity: true)
        }
    }

    private mutating func compress(_ block: [UInt8]) {
        var w = [UInt32](repeating: 0, count: 64)
        for index in 0..<16 {
            w[index] =
                UInt32(block[index * 4]) << 24
                | UInt32(block[index * 4 + 1]) << 16
                | UInt32(block[index * 4 + 2]) << 8
                | UInt32(block[index * 4 + 3])
        }
        for index in 16..<64 {
            let s0 = rotr(w[index - 15], 7) ^ rotr(w[index - 15], 18) ^ (w[index - 15] >> 3)
            let s1 = rotr(w[index - 2], 17) ^ rotr(w[index - 2], 19) ^ (w[index - 2] >> 10)
            w[index] = w[index - 16] &+ s0 &+ w[index - 7] &+ s1
        }

        var a = h[0], b = h[1], c = h[2], d = h[3]
        var e = h[4], f = h[5], g = h[6], hh = h[7]

        for index in 0..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ (~e & g)
            let temp1 = hh &+ s1 &+ ch &+ SHA256.k[index] &+ w[index]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ maj

            hh = g
            g = f
            f = e
            e = d &+ temp1
            d = c
            c = b
            b = a
            a = temp1 &+ temp2
        }

        h[0] &+= a
        h[1] &+= b
        h[2] &+= c
        h[3] &+= d
        h[4] &+= e
        h[5] &+= f
        h[6] &+= g
        h[7] &+= hh
    }

    private func rotr(_ value: UInt32, _ amount: UInt32) -> UInt32 {
        (value >> amount) | (value << (32 - amount))
    }
}

public extension Data {
    /// Lowercase hexadecimal rendering of the bytes, used for checksums.
    var hexEncodedString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
