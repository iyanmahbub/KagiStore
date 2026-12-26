//
//  SipHash.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// SipHash-2-4, the keyed hash Apple's pairing messages carry.
///
/// A pairing message is authenticated by a 64-bit value computed under a key both
/// sides derived from the SRP secret. The point is not secrecy — the message is
/// readable to anyone who captures it — but that a device can tell a message it
/// sent from one that was edited or replayed on the way.
///
/// The construction is Aumasson and Bernstein's, with two compression rounds per
/// message block and four finalisation rounds. This type is pure: no I/O, no
/// state beyond the key, and one call hashes one message. It is implemented from
/// the published specification and checked against vectors produced by an
/// independent implementation; it did not come from any of the audited sources.
public struct SipHash24: Sendable {
    /// The only key length SipHash-2-4 defines.
    public static let keyLength = 16

    public enum KeyError: Error, Equatable {
        case expectedSixteenBytes(Int)
    }

    private static let v0Initial: UInt64 = 0x736f_6d65_7073_6575
    private static let v1Initial: UInt64 = 0x646f_7261_6e64_6f6d
    private static let v2Initial: UInt64 = 0x6c79_657a_656e_6572
    private static let v3Initial: UInt64 = 0x7465_6462_7974_6573

    private let k0: UInt64
    private let k1: UInt64

    /// Creates the hasher for one key, little-endian as the specification reads it.
    public init(key: [UInt8]) throws {
        guard key.count == SipHash24.keyLength else {
            throw KeyError.expectedSixteenBytes(key.count)
        }
        k0 = SipHash24.littleEndian(key, at: 0)
        k1 = SipHash24.littleEndian(key, at: 8)
    }

    /// Creates the hasher from the two halves of an already-unpacked key.
    public init(k0: UInt64, k1: UInt64) {
        self.k0 = k0
        self.k1 = k1
    }

    /// Hashes one message. Returns the 64-bit value the wires carry.
    public func hash(_ message: [UInt8]) -> UInt64 {
        var v0 = SipHash24.v0Initial ^ k0
        var v1 = SipHash24.v1Initial ^ k1
        var v2 = SipHash24.v2Initial ^ k0
        var v3 = SipHash24.v3Initial ^ k1

        let wholeBlocks = message.count / 8
        for block in 0..<wholeBlocks {
            let word = SipHash24.littleEndian(message, at: block * 8)
            v3 ^= word
            SipHash24.round(&v0, &v1, &v2, &v3)
            SipHash24.round(&v0, &v1, &v2, &v3)
            v0 ^= word
        }

        // The final block is zero-padded and carries the message length in its top
        // byte, which is what stops "ab" + "c" from hashing as "abc".
        var tail = UInt64(message.count & 0xff) << 56
        for offset in 0..<(message.count % 8) {
            let byte = UInt64(message[wholeBlocks * 8 + offset])
            tail |= byte << (8 * UInt64(offset))
        }
        v3 ^= tail
        SipHash24.round(&v0, &v1, &v2, &v3)
        SipHash24.round(&v0, &v1, &v2, &v3)
        v0 ^= tail

        v2 ^= 0xff
        for _ in 0..<4 { SipHash24.round(&v0, &v1, &v2, &v3) }
        return v0 ^ v1 ^ v2 ^ v3
    }

    /// Convenience for the `Data` that comes off a socket.
    public func hash(_ data: Data) -> UInt64 {
        hash([UInt8](data))
    }

    /// The byte order on the wire: least significant byte first.
    public static func bytes(of value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) }
    }

    private static func littleEndian(_ bytes: [UInt8], at start: Int) -> UInt64 {
        var value: UInt64 = 0
        for offset in 0..<8 {
            value |= UInt64(bytes[start + offset]) << (8 * UInt64(offset))
        }
        return value
    }

    private static func rotateLeft(_ value: UInt64, _ amount: UInt64) -> UInt64 {
        (value << amount) | (value >> (64 - amount))
    }

    private static func round(
        _ v0: inout UInt64, _ v1: inout UInt64,
        _ v2: inout UInt64, _ v3: inout UInt64
    ) {
        v0 &+= v1
        v1 = rotateLeft(v1, 13)
        v1 ^= v0
        v0 = rotateLeft(v0, 32)
        v2 &+= v3
        v3 = rotateLeft(v3, 16)
        v3 ^= v2
        v0 &+= v3
        v3 = rotateLeft(v3, 21)
        v3 ^= v0
        v2 &+= v1
        v1 = rotateLeft(v1, 17)
        v1 ^= v2
        v2 = rotateLeft(v2, 32)
    }
}
