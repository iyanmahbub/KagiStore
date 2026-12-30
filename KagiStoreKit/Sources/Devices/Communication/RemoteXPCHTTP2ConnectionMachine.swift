//
//  RemoteXPCHTTP2ConnectionMachine.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Protocol-level HTTP/2 connection coordinator for the RSD RemoteXPC carrier.
///
/// This machine validates connection control frames and coordinates the
/// separately tested stream/flow-control state. It intentionally rejects
/// unsupported server push and does not decode HPACK header blocks; it is not
/// a complete RSD client until a compatible XPC serializer and service adapter
/// are connected above it.
public struct RemoteXPCHTTP2ConnectionMachine: Sendable, Equatable {
    public enum ConnectionState: Equatable, Sendable {
        case awaitingPeerSettings
        case active
        case draining(lastStreamIdentifier: UInt32, errorCode: UInt32)
        case closed
    }

    public enum ConnectionError: Error, Equatable, Sendable {
        case invalidState
        case invalidFrameType(UInt8)
        case invalidStreamIdentifier
        case invalidFlags
        case invalidPayloadLength
        case unexpectedSettingsAcknowledgement
        case peerPushNotSupported
        case malformedGoAway
        case malformedPing
        case malformedReset
        case malformedPriority
        case malformedHeaders
        case malformedData
        case peerGoAway(lastStreamIdentifier: UInt32, errorCode: UInt32)
    }

    public static let settingsFrameType: UInt8 = 0x4
    public static let pingFrameType: UInt8 = 0x6
    public static let goAwayFrameType: UInt8 = 0x7
    public static let windowUpdateFrameType: UInt8 = 0x8
    public static let resetStreamFrameType: UInt8 = 0x3
    public static let dataFrameType: UInt8 = 0x0
    public static let headersFrameType: UInt8 = 0x1
    public static let continuationFrameType: UInt8 = 0x9
    public static let pushPromiseFrameType: UInt8 = 0x5
    public static let priorityFrameType: UInt8 = 0x2

    public private(set) var state: ConnectionState = .awaitingPeerSettings
    public private(set) var flowControl = RemoteXPCHTTP2FlowControl()
    public private(set) var streams = RemoteXPCHTTP2StreamState()
    public private(set) var pendingSettingsAcknowledgements = 0
    public private(set) var pendingPingAcknowledgements: [Data] = []
    public private(set) var lastPeerStreamIdentifier: UInt32 = 0

    public init() {}

    /// Bytes to write before the first HTTP/2 frame.
    public static var clientPreface: Data {
        RemoteXPCHTTP2StreamState.clientConnectionPreface
    }

    /// A conservative SETTINGS frame: disable push, advertise bounded receive
    /// windows, and keep the standard maximum frame size.
    public static func initialSettingsFrame(
        initialWindowSize: UInt32 = 1_048_576,
        maximumConcurrentStreams: UInt32 = 32
    ) throws -> RemoteXPCHTTP2Frame {
        guard initialWindowSize <= 0x7fff_ffff else {
            throw ConnectionError.invalidPayloadLength
        }
        var payload = Data()
        appendSetting(0x2, value: 0, to: &payload) // ENABLE_PUSH = 0
        appendSetting(0x3, value: maximumConcurrentStreams, to: &payload)
        appendSetting(0x4, value: initialWindowSize, to: &payload)
        return RemoteXPCHTTP2Frame(
            type: settingsFrameType, flags: 0, streamIdentifier: 0, payload: payload)
    }

    /// Records one locally transmitted non-ACK SETTINGS frame.
    public mutating func noteLocalSettingsSent() throws {
        guard state != .closed else { throw ConnectionError.invalidState }
        guard pendingSettingsAcknowledgements < 16 else {
            throw ConnectionError.invalidState
        }
        pendingSettingsAcknowledgements += 1
    }

    /// Records an outstanding PING opaque payload before sending the PING.
    public mutating func notePingSent(_ opaqueData: Data) throws {
        guard state == .active, opaqueData.count == 8 else {
            throw ConnectionError.malformedPing
        }
        guard pendingPingAcknowledgements.count < 16 else {
            throw ConnectionError.invalidState
        }
        pendingPingAcknowledgements.append(opaqueData)
    }

    /// Applies one fully decoded frame. HEADERS payloads are only structurally
    /// checked here; HPACK/CONTINUATION must be handled by a higher layer.
    public mutating func receive(_ frame: RemoteXPCHTTP2Frame) throws {
        guard state != .closed else { throw ConnectionError.invalidState }

        switch frame.type {
        case Self.settingsFrameType:
            try receiveSettings(frame)
        case Self.pingFrameType:
            try receivePing(frame)
        case Self.goAwayFrameType:
            try receiveGoAway(frame)
        case Self.windowUpdateFrameType:
            try receiveWindowUpdate(frame)
        case Self.resetStreamFrameType:
            try receiveReset(frame)
        case Self.priorityFrameType:
            try receivePriority(frame)
        case Self.headersFrameType:
            try receiveHeaders(frame)
        case Self.dataFrameType:
            try receiveData(frame)
        case Self.continuationFrameType:
            // CONTINUATION is accepted only by the header-block decoder. Since
            // this machine does not own HPACK state, accepting it would lose
            // ordering guarantees.
            throw ConnectionError.malformedHeaders
        case Self.pushPromiseFrameType:
            throw ConnectionError.peerPushNotSupported
        default:
            // RFC 7540 requires unknown frame types to be ignored.
            break
        }
    }

    private mutating func receiveSettings(_ frame: RemoteXPCHTTP2Frame) throws {
        let decoded: RemoteXPCHTTP2Settings?
        do {
            decoded = try RemoteXPCHTTP2Settings.decode(frame)
        } catch {
            throw ConnectionError.invalidPayloadLength
        }
        guard let decoded else {
            guard pendingSettingsAcknowledgements > 0 else {
                throw ConnectionError.unexpectedSettingsAcknowledgement
            }
            pendingSettingsAcknowledgements -= 1
            return
        }
        try flowControl.applyPeerSettings(decoded)
        if let maximum = decoded.maximumConcurrentStreams {
            streams.applyPeerMaximumConcurrentStreams(maximum)
        }
        if state == .awaitingPeerSettings {
            state = .active
        }
    }

    private mutating func receivePing(_ frame: RemoteXPCHTTP2Frame) throws {
        guard frame.streamIdentifier == 0 else {
            throw ConnectionError.invalidStreamIdentifier
        }
        guard frame.payload.count == 8, frame.flags & 0xfe == 0 else {
            throw ConnectionError.malformedPing
        }
        if frame.flags & 0x1 != 0 {
            guard let index = pendingPingAcknowledgements.firstIndex(of: frame.payload) else {
                throw ConnectionError.malformedPing
            }
            pendingPingAcknowledgements.remove(at: index)
        }
    }

    private mutating func receiveGoAway(_ frame: RemoteXPCHTTP2Frame) throws {
        guard frame.streamIdentifier == 0, frame.flags == 0,
            frame.payload.count >= 8
        else {
            throw ConnectionError.malformedGoAway
        }
        let last = readUInt32(frame.payload, offset: 0) & 0x7fff_ffff
        let code = readUInt32(frame.payload, offset: 4)
        state = .draining(lastStreamIdentifier: last, errorCode: code)
        if code != 0 {
            throw ConnectionError.peerGoAway(lastStreamIdentifier: last, errorCode: code)
        }
    }

    private mutating func receiveWindowUpdate(_ frame: RemoteXPCHTTP2Frame) throws {
        let update: RemoteXPCHTTP2WindowUpdate
        do {
            update = try RemoteXPCHTTP2WindowUpdate.decode(frame)
        } catch {
            throw ConnectionError.invalidPayloadLength
        }
        try flowControl.applyWindowUpdate(update)
    }

    private mutating func receiveReset(_ frame: RemoteXPCHTTP2Frame) throws {
        guard frame.streamIdentifier != 0 else {
            throw ConnectionError.invalidStreamIdentifier
        }
        guard frame.flags == 0, frame.payload.count == 4 else {
            throw ConnectionError.malformedReset
        }
        try streams.reset(frame.streamIdentifier)
    }

    private func receivePriority(_ frame: RemoteXPCHTTP2Frame) throws {
        guard frame.streamIdentifier != 0 else {
            throw ConnectionError.invalidStreamIdentifier
        }
        guard frame.flags == 0, frame.payload.count == 5 else {
            throw ConnectionError.malformedPriority
        }
        let dependency = readUInt32(frame.payload, offset: 0) & 0x7fff_ffff
        guard dependency != frame.streamIdentifier else {
            throw ConnectionError.malformedPriority
        }
    }

    private mutating func receiveHeaders(_ frame: RemoteXPCHTTP2Frame) throws {
        guard frame.streamIdentifier != 0 else {
            throw ConnectionError.invalidStreamIdentifier
        }
        // PADDED and PRIORITY fields are validated before a header decoder
        // consumes the HPACK fragment.
        var offset = 0
        var padding = 0
        if frame.flags & 0x8 != 0 {
            guard let first = frame.payload.first else {
                throw ConnectionError.malformedHeaders
            }
            padding = Int(first)
            offset = 1
        }
        if frame.flags & 0x20 != 0 {
            guard frame.payload.count >= offset + 5 else {
                throw ConnectionError.malformedHeaders
            }
            let dependency = readUInt32(frame.payload, offset: offset) & 0x7fff_ffff
            guard dependency != frame.streamIdentifier else {
                throw ConnectionError.malformedHeaders
            }
            offset += 5
        }
        guard offset + padding <= frame.payload.count else {
            throw ConnectionError.malformedHeaders
        }
        let isNewStream = streams.state(for: frame.streamIdentifier) == nil
        if isNewStream {
            guard frame.streamIdentifier > lastPeerStreamIdentifier,
                frame.streamIdentifier & 1 == 1
            else { throw ConnectionError.invalidStreamIdentifier }
            // A server cannot create a client-initiated stream; response
            // HEADERS must target a stream the client already opened.
            throw ConnectionError.invalidStreamIdentifier
        }
        try streams.receiveHeaders(
            on: frame.streamIdentifier, endStream: frame.flags & 0x1 != 0)
    }

    private mutating func receiveData(_ frame: RemoteXPCHTTP2Frame) throws {
        guard frame.streamIdentifier != 0 else {
            throw ConnectionError.invalidStreamIdentifier
        }
        var payloadLength = frame.payload.count
        if frame.flags & 0x8 != 0 {
            guard let first = frame.payload.first else {
                throw ConnectionError.malformedData
            }
            let padding = Int(first)
            guard padding < frame.payload.count else {
                throw ConnectionError.malformedData
            }
            payloadLength -= padding + 1
        }
        try flowControl.consumeReceiveCredit(
            stream: frame.streamIdentifier, byteCount: frame.payload.count)
        try streams.receiveData(
            on: frame.streamIdentifier, endStream: frame.flags & 0x1 != 0)
        _ = payloadLength // flow-control counts the complete padded DATA payload.
    }

    private static func appendSetting(_ identifier: UInt16, value: UInt32, to data: inout Data) {
        data.append(UInt8(identifier >> 8))
        data.append(UInt8(identifier & 0xff))
        data.append(UInt8((value >> 24) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8(value & 0xff))
    }

    private func readUInt32(_ data: Data, offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }
}
