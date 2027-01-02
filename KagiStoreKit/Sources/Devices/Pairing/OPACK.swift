//
//  OPACK.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Typed values used by the device-pairing wire codec.
public enum OPACK {
    public enum Value: Equatable, Sendable {
        case bool(Bool)
        case int(UInt64)
        case real(Double)
        case string(String)
        case data([UInt8])
        case array([Value])
        case dictionary([String: Value])
        case null

        public var stringValue: String? {
            guard case .string(let value) = self else { return nil }
            return value
        }

        public var intValue: UInt64? {
            guard case .int(let value) = self else { return nil }
            return value
        }

        public var dataValue: [UInt8]? {
            guard case .data(let value) = self else { return nil }
            return value
        }

        public subscript(key: String) -> Value? {
            guard case .dictionary(let values) = self else { return nil }
            return values[key]
        }
    }

    public enum FormatError: Error, Equatable {
        case truncated
        case badLengthTag(UInt8)
        case backReferenceOutOfRange(index: Int, seen: Int)
        case unterminatedCollection
        case unsupportedTag(UInt8)
        case trailingBytes(Int)
        case nonStringDictionaryKey
        case nestingLimitExceeded

        public var description: String {
            switch self {
            case .truncated: return "The encoded value is incomplete."
            case .badLengthTag(let tag): return "Invalid length tag 0x\(String(tag, radix: 16))."
            case .backReferenceOutOfRange(let index, let seen):
                return "Back-reference \(index) is outside the \(seen)-entry table."
            case .unterminatedCollection: return "The collection terminator is missing."
            case .unsupportedTag(let tag): return "Unsupported value tag 0x\(String(tag, radix: 16))."
            case .trailingBytes(let count): return "\(count) trailing byte(s) remain."
            case .nonStringDictionaryKey: return "Dictionary keys must be strings."
            case .nestingLimitExceeded: return "The encoded value exceeds the nesting limit."
            }
        }
    }

    /// Encodes one value into its canonical wire representation.
    public static func encode(_ value: Value) -> [UInt8] {
        var encoder = Encoder()
        encoder.write(value)
        return encoder.bytes
    }

    /// Decodes exactly one value and rejects trailing input.
    public static func decode(_ bytes: [UInt8]) throws -> Value {
        var decoder = Decoder(bytes)
        let result = try decoder.readValue(depth: 0)
        guard decoder.offset == bytes.count else {
            throw FormatError.trailingBytes(bytes.count - decoder.offset)
        }
        return result
    }

    private struct Encoder {
        var bytes: [UInt8] = []

        mutating func write(_ value: Value) {
            switch value {
            case .bool(true): bytes.append(0x01)
            case .bool(false): bytes.append(0x02)
            case .null: bytes.append(0x04)
            case .int(let number): writeInteger(number)
            case .real(let number):
                bytes.append(0x36)
                writeLittleEndian(number.bitPattern, width: 8)
            case .string(let string):
                let payload = Array(string.utf8)
                writeLength(payload.count, inlineBase: 0x40, extendedBase: 0x61)
                bytes.append(contentsOf: payload)
            case .data(let payload):
                writeLength(payload.count, inlineBase: 0x70, extendedBase: 0x91)
                bytes.append(contentsOf: payload)
            case .array(let values):
                writeCollectionHeader(count: values.count, base: 0xD0, extended: 0xDF)
                for value in values { write(value) }
                if values.count >= 15 { bytes.append(0x03) }
            case .dictionary(let values):
                writeCollectionHeader(count: values.count, base: 0xE0, extended: 0xEF)
                for key in values.keys.sorted() {
                    write(.string(key))
                    if let value = values[key] { write(value) }
                }
                if values.count >= 15 { bytes.append(0x03) }
            }
        }

        private mutating func writeInteger(_ value: UInt64) {
            if value <= 0x27 {
                bytes.append(UInt8(value) + 0x08)
            } else if value <= 0xFF {
                bytes.append(0x30)
                writeLittleEndian(value, width: 1)
            } else if value <= 0xFFFF {
                bytes.append(0x31)
                writeLittleEndian(value, width: 2)
            } else if value <= 0xFFFF_FFFF {
                bytes.append(0x32)
                writeLittleEndian(value, width: 4)
            } else {
                bytes.append(0x33)
                writeLittleEndian(value, width: 8)
            }
        }

        private mutating func writeLength(
            _ count: Int, inlineBase: UInt8, extendedBase: UInt8
        ) {
            if count <= 32 {
                bytes.append(inlineBase + UInt8(count))
                return
            }
            let width: Int
            if count <= 0xFF {
                width = 1
            } else if count <= 0xFFFF {
                width = 2
            } else if UInt64(count) <= 0xFFFF_FFFF {
                width = 4
            } else {
                width = 8
            }
            bytes.append(extendedBase + UInt8([1, 2, 4, 8].firstIndex(of: width) ?? 3))
            writeLittleEndian(UInt64(count), width: width)
        }

        private mutating func writeCollectionHeader(
            count: Int, base: UInt8, extended: UInt8
        ) {
            bytes.append(count < 15 ? base + UInt8(count) : extended)
        }

        private mutating func writeLittleEndian(_ value: UInt64, width: Int) {
            for index in 0..<width {
                bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8)))
            }
        }
    }

    private struct Decoder {
        let bytes: [UInt8]
        var offset = 0
        var references: [Value] = []
        static let maximumDepth = 128

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        mutating func readValue(depth: Int) throws -> Value {
            guard depth <= Self.maximumDepth else { throw FormatError.nestingLimitExceeded }
            let tag = try readByte()
            switch tag {
            case 0x01: return .bool(true)
            case 0x02: return .bool(false)
            case 0x04: return .null
            case 0x08...0x2F: return .int(UInt64(tag - 0x08))
            case 0x30...0x33:
                let value = Value.int(try readUnsigned(width: 1 << Int(tag - 0x30)))
                return intern(value)
            case 0x35:
                let bits = UInt32(try readUnsigned(width: 4))
                return intern(.real(Double(Float(bitPattern: bits))))
            case 0x36:
                return intern(.real(Double(bitPattern: try readUnsigned(width: 8))))
            case 0x40...0x64:
                let length = try readPayloadLength(tag: tag, inlineBase: 0x40, extendedBase: 0x61)
                let payload = try readBytes(length)
                guard let string = String(bytes: payload, encoding: .utf8) else {
                    throw FormatError.unsupportedTag(tag)
                }
                return intern(.string(string))
            case 0x70...0x94:
                let length = try readPayloadLength(tag: tag, inlineBase: 0x70, extendedBase: 0x91)
                return intern(.data(try readBytes(length)))
            case 0xA0...0xC0:
                return try readReference(UInt64(tag - 0xA0))
            case 0xC1...0xC4:
                return try readReference(readUnsigned(width: 1 << Int(tag - 0xC1)))
            case 0xD0...0xDF:
                return try readArray(tag: tag, depth: depth)
            case 0xE0...0xEF:
                return try readDictionary(tag: tag, depth: depth)
            default:
                throw FormatError.unsupportedTag(tag)
            }
        }

        private mutating func readArray(tag: UInt8, depth: Int) throws -> Value {
            var values: [Value] = []
            if tag == 0xDF {
                while try peekByte() != 0x03 {
                    values.append(try readValue(depth: depth + 1))
                }
                offset += 1
            } else {
                let count = Int(tag - 0xD0)
                values.reserveCapacity(count)
                for _ in 0..<count { values.append(try readValue(depth: depth + 1)) }
            }
            return .array(values)
        }

        private mutating func readDictionary(tag: UInt8, depth: Int) throws -> Value {
            var values: [String: Value] = [:]
            if tag == 0xEF {
                while try peekByte() != 0x03 { try readDictionaryEntry(into: &values, depth: depth) }
                offset += 1
            } else {
                for _ in 0..<Int(tag - 0xE0) {
                    try readDictionaryEntry(into: &values, depth: depth)
                }
            }
            return .dictionary(values)
        }

        private mutating func readDictionaryEntry(
            into values: inout [String: Value], depth: Int
        ) throws {
            let key = try readValue(depth: depth + 1)
            guard case .string(let name) = key else {
                throw FormatError.nonStringDictionaryKey
            }
            values[name] = try readValue(depth: depth + 1)
        }

        private mutating func readPayloadLength(
            tag: UInt8, inlineBase: UInt8, extendedBase: UInt8
        ) throws -> Int {
            if tag <= inlineBase + 0x20 { return Int(tag - inlineBase) }
            guard tag >= extendedBase && tag <= extendedBase + 3 else {
                throw FormatError.badLengthTag(tag)
            }
            let width = 1 << Int(tag - extendedBase)
            let raw = try readUnsigned(width: width)
            guard raw <= UInt64(Int.max) else { throw FormatError.truncated }
            return Int(raw)
        }

        private mutating func readUnsigned(width: Int) throws -> UInt64 {
            let payload = try readBytes(width)
            var result: UInt64 = 0
            for (index, byte) in payload.enumerated() {
                result |= UInt64(byte) << (index * 8)
            }
            return result
        }

        private mutating func readBytes(_ count: Int) throws -> [UInt8] {
            guard count >= 0, count <= bytes.count - offset else {
                throw FormatError.truncated
            }
            let end = offset + count
            let result = Array(bytes[offset..<end])
            offset = end
            return result
        }

        private mutating func readByte() throws -> UInt8 {
            guard offset < bytes.count else { throw FormatError.truncated }
            defer { offset += 1 }
            return bytes[offset]
        }

        private mutating func peekByte() throws -> UInt8 {
            guard offset < bytes.count else { throw FormatError.unterminatedCollection }
            return bytes[offset]
        }

        private mutating func intern(_ value: Value) -> Value {
            if !references.contains(value) { references.append(value) }
            return value
        }

        private func readReference(_ index: UInt64) throws -> Value {
            guard index < UInt64(references.count) else {
                throw FormatError.backReferenceOutOfRange(
                    index: index > UInt64(Int.max) ? Int.max : Int(index),
                    seen: references.count)
            }
            return references[Int(index)]
        }
    }
}
