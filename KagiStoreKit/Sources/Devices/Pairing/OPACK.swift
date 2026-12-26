//
//  OPACK.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
//  SPDX-License-Identifier: MIT AND GPL-3.0-or-later
//
//  Adapted from an MIT-licensed Python implementation of OPACK. The verbatim
//  licence text and its copyright line are kept beside the other bundled
//  dependencies under KagiStoreKit/Dependencies, NOTICE records what was adapted,
//  and the upstream project, commit and source file are recorded in
//  docs/engineering/sources/source-provenance.md.
//
//  Differences from the original, all deliberate:
//    * Typed values instead of Python objects.
//    * Integers are unsigned. The original tests `v <= 0x27` and encodes `v + 8`,
//      so a negative number becomes an inline positive one; the format has no
//      negative form, so here it is unrepresentable instead of silently wrong.
//    * Dictionary keys must be strings. The original stringifies anything else
//      with `repr`, which produces keys no counterparty can interpret.
import Foundation

/// OPACK, Apple's compact binary encoding, as used by the pair-setup messages.
///
/// A small tagged format: booleans and small integers are single bytes, larger
/// scalars carry their length or width, and collections are either counted or
/// terminated by `0x03`. Decoding keeps a back-reference table — every sized
/// scalar is remembered the first time it is seen and later occurrences may point
/// back into that table instead of repeating bytes.
///
/// Pure: no I/O, no state beyond the call.
public enum OPACK {
    /// One encoded value.
    public enum Value: Equatable, Sendable {
        case bool(Bool)
        case int(UInt64)
        case real(Double)
        case string(String)
        case data([UInt8])
        case array([Value])
        case dictionary([String: Value])
        /// Tag `0x04`, the encoding's null.
        case null

        public var stringValue: String? {
            if case .string(let value) = self { return value }
            return nil
        }

        public var intValue: UInt64? {
            if case .int(let value) = self { return value }
            return nil
        }

        public var dataValue: [UInt8]? {
            if case .data(let value) = self { return value }
            return nil
        }

        public subscript(key: String) -> Value? {
            if case .dictionary(let entries) = self { return entries[key] }
            return nil
        }
    }

    /// Why a byte string is not an OPACK value.
    public enum FormatError: Error, Equatable {
        case truncated
        case badLengthTag(UInt8)
        case backReferenceOutOfRange(index: Int, seen: Int)
        case unterminatedCollection
        case unsupportedTag(UInt8)
        case trailingBytes(Int)
        case nonStringDictionaryKey
        case negativeIntegerNotRepresentable

        public var description: String {
            switch self {
            case .truncated:
                return "the value ends before its data does"
            case .badLengthTag(let tag):
                return "tag 0x\(String(tag, radix: 16)) is not a length tag"
            case .backReferenceOutOfRange(let index, let seen):
                return "back-reference \(index) but only \(seen) value(s) were seen"
            case .unterminatedCollection:
                return "a collection was never terminated"
            case .unsupportedTag(let tag):
                return "tag 0x\(String(tag, radix: 16)) is not an OPACK value"
            case .trailingBytes(let count):
                return "\(count) byte(s) follow the value"
            case .nonStringDictionaryKey:
                return "a dictionary key is not a string"
            case .negativeIntegerNotRepresentable:
                return "OPACK has no encoding for a negative integer"
            }
        }
    }

    // MARK: - Encoding

    /// Encodes one value.
    public static func encode(_ value: Value) -> [UInt8] {
        var out: [UInt8] = []
        append(value, to: &out)
        return out
    }

    private static func append(_ value: Value, to out: inout [UInt8]) {
        switch value {
        case .bool(true):
            out.append(0x01)
        case .bool(false):
            out.append(0x02)
        case .null:
            out.append(0x04)
        case .int(let number):
            appendInteger(number, to: &out)
        case .real(let number):
            out.append(0x36)
            out.append(contentsOf: littleEndian(UInt64(number.bitPattern), width: 8))
        case .string(let text):
            let bytes = Array(text.utf8)
            appendLength(bytes.count, inline: 0x40, ladder: (0x61, 0x62, 0x63, 0x64), to: &out)
            out.append(contentsOf: bytes)
        case .data(let bytes):
            appendLength(bytes.count, inline: 0x70, ladder: (0x91, 0x92, 0x93, 0x94), to: &out)
            out.append(contentsOf: bytes)
        case .array(let items):
            if items.count < 15 {
                out.append(0xD0 + UInt8(items.count))
            } else {
                out.append(0xDF)
            }
            for item in items { append(item, to: &out) }
            if items.count >= 15 { out.append(0x03) }
        case .dictionary(let entries):
            if entries.count < 15 {
                out.append(0xE0 + UInt8(entries.count))
            } else {
                out.append(0xEF)
            }
            // Dictionary order is not part of the value, but it is part of the
            // bytes: sort so the same dictionary always encodes identically.
            for key in entries.keys.sorted() {
                append(.string(key), to: &out)
                append(entries[key]!, to: &out)
            }
            if entries.count >= 15 { out.append(0x03) }
        }
    }

    private static func appendInteger(_ number: UInt64, to out: inout [UInt8]) {
        if number <= 0x27 {
            out.append(UInt8(number) + 8)
        } else if number <= 0xFF {
            out.append(0x30)
            out.append(UInt8(number))
        } else if number <= 0xFFFF {
            out.append(0x31)
            out.append(contentsOf: littleEndian(number, width: 2))
        } else if number <= 0xFFFF_FFFF {
            out.append(0x32)
            out.append(contentsOf: littleEndian(number, width: 4))
        } else {
            out.append(0x33)
            out.append(contentsOf: littleEndian(number, width: 8))
        }
    }

    private static func appendLength(
        _ count: Int, inline: UInt8, ladder: (UInt8, UInt8, UInt8, UInt8), to out: inout [UInt8]
    ) {
        if count <= 0x20 {
            out.append(inline + UInt8(count))
        } else if count <= 0xFF {
            out.append(ladder.0)
            out.append(UInt8(count))
        } else if count <= 0xFFFF {
            out.append(ladder.1)
            out.append(contentsOf: littleEndian(UInt64(count), width: 2))
        } else if count <= 0xFFFF_FFFF {
            out.append(ladder.2)
            out.append(contentsOf: littleEndian(UInt64(count), width: 4))
        } else {
            out.append(ladder.3)
            out.append(contentsOf: littleEndian(UInt64(count), width: 8))
        }
    }

    private static func littleEndian(_ value: UInt64, width: Int) -> [UInt8] {
        (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) }
    }

    // MARK: - Decoding

    /// Decodes exactly one value. Trailing bytes are an error, not a second value.
    public static func decode(_ bytes: [UInt8]) throws -> Value {
        var reader = Reader(bytes)
        let value = try reader.value()
        guard reader.position == bytes.count else {
            throw FormatError.trailingBytes(bytes.count - reader.position)
        }
        return value
    }

    /// The decoder's back-reference table lives here because it is per-message.
    private struct Reader {
        let data: [UInt8]
        var position = 0
        /// Scalars in the order they were first seen: sized integers, reals,
        /// strings and data. Inline integers and collections are never interned.
        var interned: [Value] = []

        init(_ data: [UInt8]) { self.data = data }

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard position + count <= data.count else { throw FormatError.truncated }
            let chunk = data[position..<(position + count)]
            position += count
            return chunk
        }

        mutating func byte() throws -> UInt8 {
            try take(1).first!
        }

        mutating func unsigned(_ width: Int) throws -> UInt64 {
            let chunk = try take(width)
            var value: UInt64 = 0
            for (offset, byte) in chunk.enumerated() {
                value |= UInt64(byte) << (8 * UInt64(offset))
            }
            return value
        }

        mutating func remember(_ value: Value) -> Value {
            if !interned.contains(value) { interned.append(value) }
            return value
        }

        mutating func sizedLength(tag: UInt8, inline: UInt8) throws -> Int {
            let firstSized = inline + 0x21
            if tag < firstSized { return Int(tag - inline) }
            let width: Int
            switch tag - firstSized {
            case 0: width = 1
            case 1: width = 2
            case 2: width = 4
            case 3: width = 8
            default: throw FormatError.badLengthTag(tag)
            }
            let length = try unsigned(width)
            guard length <= UInt64(Int.max) else { throw FormatError.truncated }
            return Int(length)
        }

        mutating func backReference(_ index: UInt64) throws -> Value {
            guard index < UInt64(interned.count) else {
                throw FormatError.backReferenceOutOfRange(
                    index: Int(index), seen: interned.count)
            }
            return interned[Int(index)]
        }

        mutating func peek() throws -> UInt8 {
            guard position < data.count else { throw FormatError.unterminatedCollection }
            return data[position]
        }

        mutating func value() throws -> Value {
            let tag = try byte()
            switch tag {
            case 0x01: return .bool(true)
            case 0x02: return .bool(false)
            case 0x04: return .null
            case 0x08...0x2F: return .int(UInt64(tag - 8))
            case 0x30...0x33:
                return remember(.int(try unsigned(1 << Int(tag - 0x30))))
            case 0x35:
                let bits = UInt32(truncatingIfNeeded: try unsigned(4))
                return remember(.real(Double(Float(bitPattern: bits))))
            case 0x36:
                return remember(.real(Double(bitPattern: try unsigned(8))))
            case 0x40...0x64:
                let length = try sizedLength(tag: tag, inline: 0x40)
                let chunk = try take(length)
                guard let text = String(bytes: chunk, encoding: .utf8) else {
                    throw FormatError.unsupportedTag(tag)
                }
                return remember(.string(text))
            case 0x70...0x94:
                let length = try sizedLength(tag: tag, inline: 0x70)
                return remember(.data(Array(try take(length))))
            case 0xA0...0xC0:
                return try backReference(UInt64(tag - 0xA0))
            case 0xC1...0xC4:
                return try backReference(try unsigned(1 << Int(tag - 0xC1)))
            case 0xD0...0xDF:
                var items: [Value] = []
                if tag == 0xDF {
                    while try peek() != 0x03 { items.append(try value()) }
                    position += 1
                } else {
                    for _ in 0..<(tag - 0xD0) { items.append(try value()) }
                }
                return .array(items)
            case 0xE0...0xEF:
                var entries: [String: Value] = [:]
                func entry() throws {
                    let key = try value()
                    guard let name = key.stringValue else {
                        throw FormatError.nonStringDictionaryKey
                    }
                    entries[name] = try value()
                }
                if tag == 0xEF {
                    while try peek() != 0x03 { try entry() }
                    position += 1
                } else {
                    for _ in 0..<(tag - 0xE0) { try entry() }
                }
                return .dictionary(entries)
            default:
                throw FormatError.unsupportedTag(tag)
            }
        }
    }
}
