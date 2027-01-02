//
//  SourceJSONDocumentSafety.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Bounds untrusted feed JSON before either JSONDecoder or JSONSerialization
/// allocates a tree for it.
public enum SourceJSONDocumentSafety {
    /// The bound a caller inherits when it does not name one. Public because an
    /// adapter's default argument has to be at least as visible as the adapter.
    public static let maximumByteCount = 16 * 1024 * 1024
    public static let maximumNestingDepth = 64

    static func validate(
        _ data: Data,
        maximumByteCount: Int = SourceJSONDocumentSafety.maximumByteCount,
        maximumNestingDepth: Int = SourceJSONDocumentSafety.maximumNestingDepth
    ) throws {
        guard maximumByteCount >= 0, maximumNestingDepth >= 0 else {
            throw StoreError.preconditionFailed("source JSON limits cannot be negative")
        }
        guard data.count <= maximumByteCount else {
            throw StoreError.decodingFailed(
                "source document exceeds the \(maximumByteCount)-byte limit")
        }

        var containers: [UInt8] = []
        containers.reserveCapacity(min(maximumNestingDepth, 16))
        var inString = false
        var escaped = false

        for byte in data {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    inString = false
                }
                continue
            }

            switch byte {
            case 0x22:
                inString = true
            case 0x7B, 0x5B:  // { or [
                containers.append(byte)
                guard containers.count <= maximumNestingDepth else {
                    throw StoreError.decodingFailed(
                        "source document exceeds the \(maximumNestingDepth)-level nesting limit")
                }
            case 0x7D, 0x5D:  // } or ]
                let expected: UInt8 = byte == 0x7D ? 0x7B : 0x5B
                guard containers.last == expected else {
                    throw StoreError.decodingFailed("source document has unbalanced JSON containers")
                }
                containers.removeLast()
            default:
                continue
            }
        }

        guard !inString, !escaped, containers.isEmpty else {
            throw StoreError.decodingFailed("source document has incomplete JSON containers or strings")
        }
    }
}
