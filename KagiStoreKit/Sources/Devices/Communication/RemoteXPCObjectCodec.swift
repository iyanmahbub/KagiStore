//
//  RemoteXPCObjectCodec.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Value types supported by the bounded RemoteXPC object-graph codec.
/// Unsupported kernel objects are deliberately not representable; they require
/// separately negotiated platform features outside this value model.
public indirect enum RemoteXPCValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case int64(Int64)
    case uint64(UInt64)
    case double(Double)
    case dateNanoseconds(Int64)
    case data(Data)
    case string(String)
    case uuid(UUID)
    case array([RemoteXPCValue])
    case dictionary([String: RemoteXPCValue])
    case fileTransfer(identifier: UInt64, byteCount: UInt64)
}

/// Clean-room codec for the observed RemoteXPC object version 5 primitive,
/// array, dictionary and file-transfer descriptor wire forms. It does not
/// implement Mach objects, endpoints, or undocumented future type IDs.
public enum RemoteXPCObjectCodec {
    public enum CodecError: Error, Equatable, Sendable {
        case truncated
        case invalidMagic
        case unsupportedVersion
        case unsupportedType(UInt32)
        case invalidLength
        case invalidUTF8
        case invalidStringTerminator
        case nonZeroPadding
        case duplicateDictionaryKey(String)
        case invalidDictionaryKey
        case containerLengthMismatch
        case trailingBytes
        case nestingLimitExceeded
        case objectCountLimitExceeded
        case payloadTooLarge
        case nonFiniteDouble
    }

    public static let maximumPayloadByteCount = 64 * 1_024 * 1_024
    public static let maximumNestingDepth = 64
    public static let maximumObjectCount = 100_000
    public static let maximumStringByteCount = 1 * 1_024 * 1_024

    private enum ObjectType: UInt32 {
        case null = 0x0000_1000
        case bool = 0x0000_2000
        case int64 = 0x0000_3000
        case uint64 = 0x0000_4000
        case double = 0x0000_5000
        case date = 0x0000_7000
        case data = 0x0000_8000
        case string = 0x0000_9000
        case uuid = 0x0000_a000
        case array = 0x0000_e000
        case dictionary = 0x0000_f000
        case fileTransfer = 0x0001_a000
    }

    public static func encode(_ value: RemoteXPCValue) throws -> Data {
        var output = Data()
        appendLE(RemoteXPCMessageCodec.objectMagic, to: &output)
        appendLE(RemoteXPCMessageCodec.objectVersion, to: &output)
        var objectCount = 0
        try encodeValue(
            value, into: &output, depth: 0, objectCount: &objectCount)
        guard output.count <= maximumPayloadByteCount else {
            throw CodecError.payloadTooLarge
        }
        return output
    }

    public static func decode(_ bytes: Data) throws -> RemoteXPCValue {
        guard bytes.count <= maximumPayloadByteCount else {
            throw CodecError.payloadTooLarge
        }
        guard bytes.count >= RemoteXPCMessageCodec.objectHeaderByteCount else {
            throw CodecError.truncated
        }
        var reader = Reader(data: bytes)
        guard try reader.readUInt32() == RemoteXPCMessageCodec.objectMagic else {
            throw CodecError.invalidMagic
        }
        guard try reader.readUInt32() == RemoteXPCMessageCodec.objectVersion else {
            throw CodecError.unsupportedVersion
        }
        var objectCount = 0
        let value = try decodeValue(
            from: &reader, depth: 0, objectCount: &objectCount)
        guard reader.isAtEnd else { throw CodecError.trailingBytes }
        return value
    }

    public static func encodeMessage(
        _ value: RemoteXPCValue,
        flags: UInt32 = 0x101,
        messageIdentifier: UInt64
    ) throws -> Data {
        let body = try encode(value)
        return try RemoteXPCMessageCodec.encode(
            RemoteXPCMessageEnvelope(
                flags: flags, messageIdentifier: messageIdentifier, body: body))
    }

    public static func decodeMessage(_ bytes: Data) throws
        -> (flags: UInt32, messageIdentifier: UInt64, value: RemoteXPCValue)
    {
        let envelope = try RemoteXPCMessageCodec.decode(bytes)
        return (
            envelope.flags,
            envelope.messageIdentifier,
            try decode(envelope.body)
        )
    }

    private static func encodeValue(
        _ value: RemoteXPCValue,
        into output: inout Data,
        depth: Int,
        objectCount: inout Int
    ) throws {
        guard depth <= maximumNestingDepth else { throw CodecError.nestingLimitExceeded }
        objectCount += 1
        guard objectCount <= maximumObjectCount else {
            throw CodecError.objectCountLimitExceeded
        }

        switch value {
        case .null:
            appendLE(ObjectType.null.rawValue, to: &output)
        case .bool(let value):
            appendLE(ObjectType.bool.rawValue, to: &output)
            output.append(value ? 1 : 0)
            output.append(contentsOf: [0, 0, 0])
        case .int64(let value):
            appendLE(ObjectType.int64.rawValue, to: &output)
            appendLE(value, to: &output)
        case .uint64(let value):
            appendLE(ObjectType.uint64.rawValue, to: &output)
            appendLE(value, to: &output)
        case .double(let value):
            guard value.isFinite else { throw CodecError.nonFiniteDouble }
            appendLE(ObjectType.double.rawValue, to: &output)
            appendLE(value.bitPattern, to: &output)
        case .dateNanoseconds(let value):
            appendLE(ObjectType.date.rawValue, to: &output)
            appendLE(value, to: &output)
        case .data(let value):
            guard value.count <= maximumPayloadByteCount else {
                throw CodecError.payloadTooLarge
            }
            appendLE(ObjectType.data.rawValue, to: &output)
            appendLengthAndPaddedBytes(value, to: &output)
        case .string(let value):
            let raw = Data(value.utf8)
            guard raw.count <= maximumStringByteCount,
                !raw.contains(0)
            else { throw CodecError.invalidLength }
            appendLE(ObjectType.string.rawValue, to: &output)
            var terminated = raw
            terminated.append(0)
            appendLengthAndPaddedBytes(terminated, to: &output)
        case .uuid(let value):
            appendLE(ObjectType.uuid.rawValue, to: &output)
            var tuple = value.uuid
            withUnsafeBytes(of: &tuple) { output.append(contentsOf: $0) }
        case .array(let values):
            guard values.count <= maximumObjectCount else {
                throw CodecError.objectCountLimitExceeded
            }
            var payload = Data()
            for item in values {
                try encodeValue(
                    item, into: &payload, depth: depth + 1, objectCount: &objectCount)
            }
            appendLE(ObjectType.array.rawValue, to: &output)
            appendLE(UInt32(payload.count), to: &output)
            appendLE(UInt32(values.count), to: &output)
            output.append(payload)
        case .dictionary(let values):
            guard values.count <= maximumObjectCount else {
                throw CodecError.objectCountLimitExceeded
            }
            var payload = Data()
            appendLE(UInt32(values.count), to: &payload)
            for key in values.keys.sorted() {
                let keyBytes = Data(key.utf8)
                guard !keyBytes.isEmpty, keyBytes.count <= maximumStringByteCount,
                    !keyBytes.contains(0)
                else { throw CodecError.invalidDictionaryKey }
                var terminated = keyBytes
                terminated.append(0)
                appendPadded(terminated, to: &payload)
                guard let item = values[key] else { continue }
                try encodeValue(
                    item, into: &payload, depth: depth + 1, objectCount: &objectCount)
            }
            appendContainer(ObjectType.dictionary, payload: payload, to: &output)
        case .fileTransfer(let identifier, let byteCount):
            appendLE(ObjectType.fileTransfer.rawValue, to: &output)
            appendLE(identifier, to: &output)
            try encodeValue(
                .dictionary(["s": .uint64(byteCount)]),
                into: &output,
                depth: depth + 1,
                objectCount: &objectCount)
        }

        guard output.count <= maximumPayloadByteCount else {
            throw CodecError.payloadTooLarge
        }
    }

    private static func decodeValue(
        from reader: inout Reader,
        depth: Int,
        objectCount: inout Int
    ) throws -> RemoteXPCValue {
        guard depth <= maximumNestingDepth else { throw CodecError.nestingLimitExceeded }
        objectCount += 1
        guard objectCount <= maximumObjectCount else {
            throw CodecError.objectCountLimitExceeded
        }
        let rawType = try reader.readUInt32()
        guard let type = ObjectType(rawValue: rawType) else {
            throw CodecError.unsupportedType(rawType)
        }
        switch type {
        case .null:
            return .null
        case .bool:
            let value = try reader.readByte()
            guard value <= 1 else { throw CodecError.invalidLength }
            try reader.requireZeroPadding(3)
            return .bool(value == 1)
        case .int64:
            return .int64(try reader.readInt64())
        case .uint64:
            return .uint64(try reader.readUInt64())
        case .double:
            let value = Double(bitPattern: try reader.readUInt64())
            guard value.isFinite else { throw CodecError.nonFiniteDouble }
            return .double(value)
        case .date:
            return .dateNanoseconds(try reader.readInt64())
        case .data:
            let data = try reader.readLengthPrefixedBytes(
                maximumLength: maximumPayloadByteCount, nulTerminated: false)
            return .data(data)
        case .string:
            let data = try reader.readLengthPrefixedBytes(
                maximumLength: maximumStringByteCount + 1, nulTerminated: true)
            guard let value = String(data: data, encoding: .utf8) else {
                throw CodecError.invalidUTF8
            }
            return .string(value)
        case .uuid:
            let bytes = try reader.readBytes(count: 16)
            let value = UUID(
                uuid: (
                    bytes[0], bytes[1], bytes[2], bytes[3],
                    bytes[4], bytes[5], bytes[6], bytes[7],
                    bytes[8], bytes[9], bytes[10], bytes[11],
                    bytes[12], bytes[13], bytes[14], bytes[15]
                ))
            return .uuid(value)
        case .array:
            let encodedObjectsLength = Int(try reader.readUInt32())
            guard encodedObjectsLength <= maximumPayloadByteCount else {
                throw CodecError.payloadTooLarge
            }
            let count = try reader.readUInt32()
            guard count <= maximumObjectCount else {
                throw CodecError.objectCountLimitExceeded
            }
            var payload = Reader(data: try reader.readBytes(count: encodedObjectsLength))
            var values: [RemoteXPCValue] = []
            values.reserveCapacity(Int(count))
            for _ in 0..<count {
                values.append(
                    try decodeValue(
                        from: &payload, depth: depth + 1, objectCount: &objectCount))
            }
            guard payload.isAtEnd else { throw CodecError.containerLengthMismatch }
            return .array(values)
        case .dictionary:
            var payload = try reader.readLengthPrefixedReader(
                maximumLength: maximumPayloadByteCount)
            let count = try payload.readUInt32()
            guard count <= maximumObjectCount else {
                throw CodecError.objectCountLimitExceeded
            }
            var values: [String: RemoteXPCValue] = [:]
            values.reserveCapacity(Int(count))
            for _ in 0..<count {
                let keyData = try payload.readCString(maximumLength: maximumStringByteCount)
                guard let key = String(data: keyData, encoding: .utf8),
                    !key.isEmpty
                else { throw CodecError.invalidDictionaryKey }
                guard values[key] == nil else {
                    throw CodecError.duplicateDictionaryKey(key)
                }
                values[key] = try decodeValue(
                    from: &payload, depth: depth + 1, objectCount: &objectCount)
            }
            guard payload.isAtEnd else { throw CodecError.containerLengthMismatch }
            return .dictionary(values)
        case .fileTransfer:
            let identifier = try reader.readUInt64()
            guard
                case .dictionary(let metadata) = try decodeValue(
                    from: &reader, depth: depth + 1, objectCount: &objectCount),
                case .uint64(let byteCount)? = metadata["s"]
            else {
                throw CodecError.invalidLength
            }
            return .fileTransfer(identifier: identifier, byteCount: byteCount)
        }
    }

    private static func appendContainer(
        _ type: ObjectType, payload: Data, to output: inout Data
    ) {
        appendLE(type.rawValue, to: &output)
        appendLE(UInt32(payload.count), to: &output)
        output.append(payload)
    }

    private static func appendLengthAndPaddedBytes(_ bytes: Data, to output: inout Data) {
        appendLE(UInt32(bytes.count), to: &output)
        appendPadded(bytes, to: &output)
    }

    private static func appendPadded(_ bytes: Data, to output: inout Data) {
        output.append(bytes)
        let padding = (4 - bytes.count % 4) % 4
        if padding > 0 { output.append(contentsOf: repeatElement(0, count: padding)) }
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private struct Reader {
        let data: Data
        var offset = 0

        var isAtEnd: Bool { offset == data.count }
        var remaining: Int { data.count - offset }

        mutating func readByte() throws -> UInt8 {
            guard remaining >= 1 else { throw CodecError.truncated }
            defer { offset += 1 }
            return data[offset]
        }

        mutating func readUInt32() throws -> UInt32 {
            let bytes = try readBytes(count: 4)
            return
                (UInt32(bytes[0]) | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24))
        }

        mutating func readUInt64() throws -> UInt64 {
            let bytes = try readBytes(count: 8)
            return (0..<8).reduce(UInt64.zero) {
                $0 | (UInt64(bytes[$1]) << ($1 * 8))
            }
        }

        mutating func readInt64() throws -> Int64 {
            Int64(bitPattern: try readUInt64())
        }

        mutating func readBytes(count: Int) throws -> Data {
            guard count >= 0, count <= remaining else { throw CodecError.truncated }
            let result = Data(data[offset..<(offset + count)])
            offset += count
            return result
        }

        mutating func requireZeroPadding(_ count: Int) throws {
            let bytes = try readBytes(count: count)
            guard bytes.allSatisfy({ $0 == 0 }) else {
                throw CodecError.nonZeroPadding
            }
        }

        mutating func readLengthPrefixedReader(maximumLength: Int) throws -> Reader {
            let length = Int(try readUInt32())
            guard length <= maximumLength else { throw CodecError.payloadTooLarge }
            let payload = try readBytes(count: length)
            return Reader(data: payload)
        }

        mutating func readLengthPrefixedBytes(
            maximumLength: Int,
            nulTerminated: Bool
        ) throws -> Data {
            let length = Int(try readUInt32())
            guard length <= maximumLength else { throw CodecError.payloadTooLarge }
            let paddedLength = (length + 3) & ~3
            let bytes = try readBytes(count: paddedLength)
            let value = Data(bytes.prefix(length))
            guard bytes.dropFirst(length).allSatisfy({ $0 == 0 }) else {
                throw CodecError.nonZeroPadding
            }
            if nulTerminated {
                guard value.last == 0 else { throw CodecError.invalidStringTerminator }
                return Data(value.dropLast())
            }
            return value
        }

        mutating func readCString(maximumLength: Int) throws -> Data {
            let start = offset
            let limit = min(data.count, start + maximumLength + 1)
            guard let terminator = data[start..<limit].firstIndex(of: 0) else {
                throw CodecError.invalidStringTerminator
            }
            let value = Data(data[start..<terminator])
            let consumed = terminator - start + 1
            offset = start + ((consumed + 3) & ~3)
            guard offset <= data.count else { throw CodecError.truncated }
            guard data[(terminator + 1)..<offset].allSatisfy({ $0 == 0 }) else {
                throw CodecError.nonZeroPadding
            }
            return value
        }
    }
}
