//
//  RemoteXPCWireCodec.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// A single HTTP/2 frame. Payload bytes remain opaque until the relevant
/// HTTP/2 extension or RemoteXPC layer owns them.
public struct RemoteXPCHTTP2Frame: Equatable, Sendable {
    public let type: UInt8
    public let flags: UInt8
    public let streamIdentifier: UInt32
    public let payload: Data

    public init(type: UInt8, flags: UInt8, streamIdentifier: UInt32, payload: Data) {
        self.type = type
        self.flags = flags
        self.streamIdentifier = streamIdentifier & 0x7fff_ffff
        self.payload = payload
    }
}

/// Incremental RFC 7540 frame decoder for the RSD HTTP/2 carrier.
///
/// This codec deliberately does not implement HPACK, stream state, SETTINGS
/// negotiation or flow control. A caller must implement those layers before
/// treating an HTTP/2 connection as an RSD/RemoteXPC client.
public struct RemoteXPCHTTP2FrameCodec: Sendable {
    public enum CodecError: Error, Equatable, Sendable {
        case invalidFrameLength
        case frameTooLarge
        case reservedStreamBitSet
        case bufferLimitExceeded
        case poisoned
    }

    public static let headerByteCount = 9
    public static let defaultMaximumFrameSize = 16_384
    public static let maximumAllowedFrameSize = 16_777_215
    public static let maximumBufferedByteCount = 2 * (headerByteCount + maximumAllowedFrameSize)

    private var buffer = Data()
    private var isPoisoned = false

    public init() {}
    public var bufferedByteCount: Int { buffer.count }

    public mutating func append(_ bytes: Data) throws {
        guard !isPoisoned else { throw CodecError.poisoned }
        guard bytes.count <= Self.maximumBufferedByteCount - buffer.count else {
            isPoisoned = true
            buffer.removeAll(keepingCapacity: false)
            throw CodecError.bufferLimitExceeded
        }
        buffer.append(bytes)
    }

    /// Returns the next complete frame, retaining any following frame bytes.
    public mutating func nextFrame(
        maximumFrameSize: Int = Self.defaultMaximumFrameSize
    ) throws -> RemoteXPCHTTP2Frame? {
        guard !isPoisoned else { throw CodecError.poisoned }
        guard (1...Self.maximumAllowedFrameSize).contains(maximumFrameSize) else {
            throw CodecError.invalidFrameLength
        }
        guard buffer.count >= Self.headerByteCount else { return nil }
        let bytes = [UInt8](buffer.prefix(Self.headerByteCount))
        let length = (Int(bytes[0]) << 16) | (Int(bytes[1]) << 8) | Int(bytes[2])
        guard length <= maximumFrameSize else {
            poison()
            throw CodecError.frameTooLarge
        }
        guard buffer.count >= Self.headerByteCount + length else { return nil }
        let rawStream = (UInt32(bytes[5]) << 24)
            | (UInt32(bytes[6]) << 16)
            | (UInt32(bytes[7]) << 8)
            | UInt32(bytes[8])
        guard rawStream & 0x8000_0000 == 0 else {
            poison()
            throw CodecError.reservedStreamBitSet
        }
        let frame = RemoteXPCHTTP2Frame(
            type: bytes[3],
            flags: bytes[4],
            streamIdentifier: rawStream,
            payload: Data(buffer[Self.headerByteCount..<(Self.headerByteCount + length)])
        )
        buffer.removeFirst(Self.headerByteCount + length)
        return frame
    }

    public static func encode(_ frame: RemoteXPCHTTP2Frame) throws -> Data {
        guard frame.payload.count <= maximumAllowedFrameSize else {
            throw CodecError.frameTooLarge
        }
        let length = frame.payload.count
        var result = Data([
            UInt8((length >> 16) & 0xff),
            UInt8((length >> 8) & 0xff),
            UInt8(length & 0xff),
            frame.type,
            frame.flags
        ])
        let stream = frame.streamIdentifier & 0x7fff_ffff
        result.append(UInt8((stream >> 24) & 0xff))
        result.append(UInt8((stream >> 16) & 0xff))
        result.append(UInt8((stream >> 8) & 0xff))
        result.append(UInt8(stream & 0xff))
        result.append(frame.payload)
        return result
    }

    private mutating func poison() {
        isPoisoned = true
        buffer.removeAll(keepingCapacity: false)
    }
}

/// The outer RemoteXPC message header. The XPC object body is intentionally
/// opaque here; serialization is a separate layer with its own compatibility tests.
public struct RemoteXPCMessageEnvelope: Equatable, Sendable {
    public let flags: UInt32
    public let messageIdentifier: UInt64
    public let body: Data

    public init(flags: UInt32, messageIdentifier: UInt64, body: Data) {
        self.flags = flags
        self.messageIdentifier = messageIdentifier
        self.body = body
    }
}

/// RemoteXPC message framing used inside HTTP/2 DATA payloads.
public enum RemoteXPCMessageCodec {
    public enum CodecError: Error, Equatable, Sendable {
        case invalidMagic
        case unsupportedBodyVersion
        case emptyBody
        case bodyTooLarge
        case truncatedMessage
        case trailingBytes
    }

    public static let messageMagic: UInt32 = 0x29B0_0B92
    public static let objectMagic: UInt32 = 0x4213_3742
    public static let objectVersion: UInt32 = 5
    public static let messageHeaderByteCount = 24
    public static let objectHeaderByteCount = 8
    public static let maximumBodyByteCount = 64 * 1_024 * 1_024

    public static func encode(_ message: RemoteXPCMessageEnvelope) throws -> Data {
        guard !message.body.isEmpty else { throw CodecError.emptyBody }
        guard message.body.count <= maximumBodyByteCount else {
            throw CodecError.bodyTooLarge
        }
        var result = Data()
        appendLE(messageMagic, to: &result)
        appendLE(message.flags, to: &result)
        appendLE(UInt64(message.body.count), to: &result)
        appendLE(message.messageIdentifier, to: &result)
        result.append(message.body)
        return result
    }

    /// Decodes exactly one complete message; callers must not silently discard
    /// bytes because HTTP/2 DATA frame boundaries need not equal XPC message boundaries.
    public static func decode(_ bytes: Data) throws -> RemoteXPCMessageEnvelope {
        guard bytes.count >= messageHeaderByteCount else {
            throw CodecError.truncatedMessage
        }
        let magic = readLE32(bytes, offset: 0)
        guard magic == messageMagic else { throw CodecError.invalidMagic }
        let bodyLength64 = readLE64(bytes, offset: 8)
        guard bodyLength64 > 0 else { throw CodecError.emptyBody }
        guard bodyLength64 <= UInt64(maximumBodyByteCount) else {
            throw CodecError.bodyTooLarge
        }
        let bodyLength = Int(bodyLength64)
        guard bytes.count >= messageHeaderByteCount + bodyLength else {
            throw CodecError.truncatedMessage
        }
        guard bytes.count == messageHeaderByteCount + bodyLength else {
            throw CodecError.trailingBytes
        }
        return RemoteXPCMessageEnvelope(
            flags: readLE32(bytes, offset: 4),
            messageIdentifier: readLE64(bytes, offset: 16),
            body: Data(bytes[messageHeaderByteCount...])
        )
    }

    /// Prefix for a serialized XPC object graph. Object encoding is intentionally
    /// not guessed; only the protocol's fixed magic and version are emitted here.
    public static func makeObjectHeader() -> Data {
        var data = Data()
        appendLE(objectMagic, to: &data)
        appendLE(objectVersion, to: &data)
        return data
    }

    public static func validateObjectHeader(_ data: Data) throws {
        guard data.count >= objectHeaderByteCount else { throw CodecError.truncatedMessage }
        guard readLE32(data, offset: 0) == objectMagic else { throw CodecError.invalidMagic }
        guard readLE32(data, offset: 4) == objectVersion else {
            throw CodecError.unsupportedBodyVersion
        }
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func readLE32(_ data: Data, offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32.zero) { value, index in
            value | (UInt32(data[offset + index]) << (index * 8))
        }
    }

    private static func readLE64(_ data: Data, offset: Int) -> UInt64 {
        (0..<8).reduce(UInt64.zero) { value, index in
            value | (UInt64(data[offset + index]) << (index * 8))
        }
    }
}
