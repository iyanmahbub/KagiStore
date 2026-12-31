//
//  RemoteXPCHTTP2BootstrapSequence.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Builds the exact HTTP/2 + RemoteXPC channel bootstrap used before the
/// device's RSD Handshake dictionary is sent.
///
/// This is a wire-sequence builder, not a socket or authenticated tunnel. The
/// caller must already have a trusted route to the device's RSD endpoint.
public enum RemoteXPCHTTP2BootstrapSequence {
    public enum BootstrapError: Error, Equatable, Sendable {
        case invalidWindowSize
        case invalidConcurrentStreamCount
        case invalidHandshakeMessage
    }

    public static let clientPreface = Data(
        "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8
    )
    public static let rootChannel: UInt32 = 1
    public static let replyChannel: UInt32 = 3
    public static let defaultMaximumConcurrentStreams: UInt32 = 100
    public static let defaultInitialStreamWindow: UInt32 = 16 * 1_024 * 1_024
    public static let defaultConnectionWindowIncrement: UInt32 =
        defaultInitialStreamWindow - 65_535

    /// Returns the ordered preface and frames that initialize a modern
    /// RemoteXPC HTTP/2 connection. The order is protocol-significant:
    /// stream 3 HEADERS must exist before stream 1's termination marker.
    public static func makeInitialBytes(
        maximumConcurrentStreams: UInt32 = defaultMaximumConcurrentStreams,
        initialStreamWindow: UInt32 = defaultInitialStreamWindow
    ) throws -> Data {
        guard maximumConcurrentStreams > 0 else {
            throw BootstrapError.invalidConcurrentStreamCount
        }
        guard initialStreamWindow >= 65_535,
            initialStreamWindow <= 0x7fff_ffff
        else {
            throw BootstrapError.invalidWindowSize
        }

        let increment = initialStreamWindow - 65_535
        var bytes = clientPreface
        let settings = try makeSettingsFrame(
            maximumConcurrentStreams: maximumConcurrentStreams,
            initialStreamWindow: initialStreamWindow
        )
        bytes.append(try RemoteXPCHTTP2FrameCodec.encode(settings))

        if increment > 0 {
            bytes.append(
                try RemoteXPCHTTP2FrameCodec.encode(
                    RemoteXPCHTTP2Frame(
                        type: 0x8,
                        flags: 0,
                        streamIdentifier: 0,
                        payload: bigEndianUInt32(increment)
                    )
                ))
        }

        bytes.append(
            try RemoteXPCHTTP2FrameCodec.encode(
                RemoteXPCHTTP2Frame(
                    type: 0x1, flags: 0x4,
                    streamIdentifier: rootChannel, payload: Data()
                )
            ))
        bytes.append(
            try RemoteXPCHTTP2FrameCodec.encode(
                RemoteXPCHTTP2Frame(
                    type: 0x0, flags: 0,
                    streamIdentifier: rootChannel,
                    payload: emptyRemoteXPCWrapper(flags: 0x0000_0001, messageIdentifier: 0)
                )
            ))
        bytes.append(
            try RemoteXPCHTTP2FrameCodec.encode(
                RemoteXPCHTTP2Frame(
                    type: 0x1, flags: 0x4,
                    streamIdentifier: replyChannel, payload: Data()
                )
            ))
        bytes.append(
            try RemoteXPCHTTP2FrameCodec.encode(
                RemoteXPCHTTP2Frame(
                    type: 0x0, flags: 0,
                    streamIdentifier: rootChannel,
                    payload: emptyRemoteXPCWrapper(flags: 0x0000_0201, messageIdentifier: 0)
                )
            ))
        bytes.append(
            try RemoteXPCHTTP2FrameCodec.encode(
                RemoteXPCHTTP2Frame(
                    type: 0x0, flags: 0,
                    streamIdentifier: replyChannel,
                    payload: emptyRemoteXPCWrapper(flags: 0x0040_0001, messageIdentifier: 0)
                )
            ))
        return bytes
    }

    /// The device's dictionary handshake is the first root-channel message
    /// after the empty channel bootstrap and therefore starts at message ID 1.
    public static func makeDeviceHandshakeMessage(
        peerIdentifier: UUID
    ) throws -> Data {
        try RemoteServiceDiscoveryHandshake.makeRequest(
            peerIdentifier: peerIdentifier,
            messageIdentifier: 1
        )
    }

    private static func makeSettingsFrame(
        maximumConcurrentStreams: UInt32,
        initialStreamWindow: UInt32
    ) throws -> RemoteXPCHTTP2Frame {
        var payload = Data()
        appendSetting(identifier: 0x3, value: maximumConcurrentStreams, to: &payload)
        appendSetting(identifier: 0x4, value: initialStreamWindow, to: &payload)
        return RemoteXPCHTTP2Frame(
            type: 0x4, flags: 0, streamIdentifier: 0, payload: payload
        )
    }

    private static func appendSetting(
        identifier: UInt16,
        value: UInt32,
        to data: inout Data
    ) {
        data.append(UInt8((identifier >> 8) & 0xff))
        data.append(UInt8(identifier & 0xff))
        data.append(contentsOf: bigEndianUInt32(value))
    }

    private static func bigEndianUInt32(_ value: UInt32) -> Data {
        Data([
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff),
        ])
    }

    /// XPC channel-control wrappers may have no payload. The 24-byte wrapper
    /// header still carries the magic, flags, zero body length and message ID.
    private static func emptyRemoteXPCWrapper(
        flags: UInt32,
        messageIdentifier: UInt64
    ) -> Data {
        var data = Data()
        appendLittleEndian(RemoteXPCMessageCodec.messageMagic, to: &data)
        appendLittleEndian(flags, to: &data)
        appendLittleEndian(UInt64(0), to: &data)
        appendLittleEndian(messageIdentifier, to: &data)
        return data
    }

    private static func appendLittleEndian<T: FixedWidthInteger>(
        _ value: T,
        to data: inout Data
    ) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
