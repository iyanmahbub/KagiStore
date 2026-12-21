//
//  CRC32.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// CRC-32 (IEEE 802.3) as ZIP entries require it.
public enum CRC32 {
    private static let table: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var value = UInt32(index)
            for _ in 0..<8 {
                value =
                    (value & 1) == 1
                    ? 0xEDB8_8320 ^ (value >> 1)
                    : value >> 1
            }
            return value
        }
    }()

    /// Computes the CRC-32 of a byte sequence.
    public static func checksum<S: Sequence>(_ bytes: S) -> UInt32 where S.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            let index = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = table[index] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    /// Computes the CRC-32 of a block of data.
    public static func checksum(_ data: Data) -> UInt32 {
        checksum([UInt8](data))
    }

    /// Eight-digit lowercase hex, the form ZIP central directories store.
    public static func hex(_ data: Data) -> String {
        String(format: "%08x", checksum(data))
    }
}
