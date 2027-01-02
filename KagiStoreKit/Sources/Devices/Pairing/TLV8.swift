//
//  TLV8.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// TLV8: the type-length-value framing Apple's pairing messages are built from.
///
/// Each field is one type byte, one length byte, and up to 255 bytes of value.
/// A value longer than 255 bytes is sent as consecutive chunks of the same type,
/// and a reader joins them back together — so a decoded field is not the same
/// thing as a wire item, which is the mistake this type's two halves exist to
/// prevent.
///
/// Pure framing: no interpretation of any type, no I/O. Written from the format
/// itself, not from any of the audited sources.
public enum TLV8 {
    /// The largest value a single wire item can carry.
    public static let maximumValueLength = 255

    /// One field, after chunks of the same type have been joined.
    public struct Item: Equatable, Sendable {
        public let type: UInt8
        public let value: [UInt8]

        public init(type: UInt8, value: [UInt8]) {
            self.type = type
            self.value = value
        }

        /// Convenience for the string fields pairing messages are full of.
        public init(type: UInt8, string: String) {
            self.init(type: type, value: Array(string.utf8))
        }

        /// The value read as UTF-8, or `nil` when it is not text.
        public var string: String? {
            String(bytes: value, encoding: .utf8)
        }
    }

    /// Why a byte string is not TLV8.
    public enum FormatError: Error, Equatable {
        /// A type byte sat at the end of the buffer with no length after it.
        case missingLength(type: UInt8)
        /// The declared length runs past the end of the buffer.
        case truncatedValue(type: UInt8, declared: Int, available: Int)

        public var description: String {
            switch self {
            case .missingLength(let type):
                return "field 0x\(String(type, radix: 16)) has no length byte"
            case .truncatedValue(let type, let declared, let available):
                return "field 0x\(String(type, radix: 16)) declares \(declared) byte(s) "
                    + "but \(available) are present"
            }
        }
    }

    /// Frames items, splitting any value longer than 255 bytes into chunks.
    public static func encode(_ items: [Item]) -> [UInt8] {
        var out: [UInt8] = []
        for item in items {
            if item.value.isEmpty {
                out.append(item.type)
                out.append(0)
                continue
            }
            var offset = 0
            while offset < item.value.count {
                let end = min(offset + maximumValueLength, item.value.count)
                out.append(item.type)
                out.append(UInt8(end - offset))
                out.append(contentsOf: item.value[offset..<end])
                offset = end
            }
        }
        return out
    }

    /// Reads items, joining consecutive chunks of the same type.
    ///
    /// A malformed buffer throws; it never returns a partial result dressed up as
    /// a whole one.
    public static func decode(_ bytes: [UInt8]) throws -> [Item] {
        var items: [Item] = []
        var index = 0
        while index < bytes.count {
            let type = bytes[index]
            guard index + 1 < bytes.count else {
                throw FormatError.missingLength(type: type)
            }
            let length = Int(bytes[index + 1])
            let start = index + 2
            guard start + length <= bytes.count else {
                throw FormatError.truncatedValue(
                    type: type, declared: length, available: bytes.count - start)
            }
            let chunk = Array(bytes[start..<(start + length)])
            // TLV8 uses adjacent same-type chunks only when the preceding
            // wire chunk was full (255 bytes). Repeated short fields are
            // distinct values; the 0xFF/0x00 separator also ends a run.
            if type != 0xFF,
                let last = items.last,
                last.type == type,
                last.value.count.isMultiple(of: maximumValueLength),
                !last.value.isEmpty
            {
                items[items.count - 1] = Item(type: type, value: last.value + chunk)
            } else {
                items.append(Item(type: type, value: chunk))
            }
            index = start + length
        }
        return items
    }

    /// All decoded fields of a type, preserving distinct repeated values.
    public static func values(of type: UInt8, in items: [Item]) -> [[UInt8]] {
        items.filter { $0.type == type }.map(\\.value)
    }

    /// The only item of a type, or `nil` when it is absent or duplicated.
    /// Security-sensitive protocol fields should use this rather than silently
    /// accepting the first of several conflicting values.
    public static func uniqueValue(of type: UInt8, in items: [Item]) -> [UInt8]? {
        let matches = values(of: type, in: items)
        guard matches.count == 1 else { return nil }
        return matches[0]
    }

    /// The first item of a type, or `nil`. Prefer `uniqueValue` for protocol fields.
    public static func value(of type: UInt8, in items: [Item]) -> [UInt8]? {
        items.first { $0.type == type }?.value
    }
}
