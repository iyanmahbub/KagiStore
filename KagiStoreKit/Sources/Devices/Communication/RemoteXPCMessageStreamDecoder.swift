//
//  RemoteXPCMessageStreamDecoder.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Incremental decoder for RemoteXPC messages carried across HTTP/2 DATA
/// frames. HTTP/2 frame boundaries are not message boundaries; this decoder
/// retains partial messages and emits coalesced messages one at a time.
public struct RemoteXPCMessageStreamDecoder: Sendable {
    public enum DecoderError: Error, Equatable, Sendable {
        case poisoned
        case bufferLimitExceeded
        case invalidMagic
        case emptyBody
        case bodyTooLarge
    }

    public static let maximumBufferedByteCount =
        RemoteXPCMessageCodec.messageHeaderByteCount + RemoteXPCMessageCodec.maximumBodyByteCount

    private var buffer = Data()
    private var isPoisoned = false

    public init() {}

    public var bufferedByteCount: Int { buffer.count }

    public mutating func append(_ bytes: Data) throws {
        guard !isPoisoned else { throw DecoderError.poisoned }
        guard bytes.count <= Self.maximumBufferedByteCount - buffer.count else {
            poison()
            throw DecoderError.bufferLimitExceeded
        }
        buffer.append(bytes)
    }

    /// Returns nil until a complete message is buffered. Invalid framing
    /// poisons the decoder so later bytes cannot be reinterpreted after loss
    /// of message alignment.
    public mutating func nextMessage() throws -> RemoteXPCMessageEnvelope? {
        guard !isPoisoned else { throw DecoderError.poisoned }
        let headerSize = RemoteXPCMessageCodec.messageHeaderByteCount
        guard buffer.count >= headerSize else { return nil }

        let magic = readUInt32LE(at: 0)
        guard magic == RemoteXPCMessageCodec.messageMagic else {
            poison()
            throw DecoderError.invalidMagic
        }
        let length = readUInt64LE(at: 8)
        guard length > 0 else {
            poison()
            throw DecoderError.emptyBody
        }
        guard length <= UInt64(RemoteXPCMessageCodec.maximumBodyByteCount) else {
            poison()
            throw DecoderError.bodyTooLarge
        }
        let total = headerSize + Int(length)
        guard buffer.count >= total else { return nil }

        let messageBytes = Data(buffer.prefix(total))
        let message: RemoteXPCMessageEnvelope
        do {
            message = try RemoteXPCMessageCodec.decode(messageBytes)
        } catch {
            poison()
            throw DecoderError.invalidMagic
        }
        buffer.removeFirst(total)
        return message
    }

    /// Decodes the next envelope and its versioned XPC object graph as one
    /// operation. An invalid object body poisons the stream because its request
    /// correlation cannot safely continue after a malformed peer message.
    public mutating func nextObjectMessage() throws -> RemoteXPCDecodedMessage? {
        guard let envelope = try nextMessage() else { return nil }
        do {
            let object = try RemoteXPCObjectCodec.decode(envelope.body)
            return RemoteXPCDecodedMessage(
                flags: envelope.flags,
                messageIdentifier: envelope.messageIdentifier,
                object: object)
        } catch {
            poison()
            throw error
        }
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
        isPoisoned = false
    }

    private mutating func poison() {
        isPoisoned = true
        buffer.removeAll(keepingCapacity: false)
    }

    private func readUInt32LE(at offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32.zero) { value, index in
            value | (UInt32(buffer[offset + index]) << (index * 8))
        }
    }

    private func readUInt64LE(at offset: Int) -> UInt64 {
        (0..<8).reduce(UInt64.zero) { value, index in
            value | (UInt64(buffer[offset + index]) << (index * 8))
        }
    }
}


/// A fully decoded RemoteXPC message with its wrapper metadata preserved.
public struct RemoteXPCDecodedMessage: Sendable, Equatable {
    public let flags: UInt32
    public let messageIdentifier: UInt64
    public let object: RemoteXPCValue

    public init(flags: UInt32, messageIdentifier: UInt64, object: RemoteXPCValue) {
        self.flags = flags
        self.messageIdentifier = messageIdentifier
        self.object = object
    }
}
