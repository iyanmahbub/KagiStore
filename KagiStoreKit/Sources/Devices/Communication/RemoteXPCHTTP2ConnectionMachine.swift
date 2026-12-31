//
//  RemoteXPCHTTP2ConnectionMachine.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Protocol-level HTTP/2 connection coordinator for the RSD RemoteXPC carrier.
///
/// This machine validates connection control frames, coordinates stream and
/// flow-control state, and provides bounded HPACK decoding for completed header
/// blocks. It is not a complete RSD client until socket-backed transport and
/// authenticated service adapters are connected above it.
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
        case headerBlockTooLarge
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
    public private(set) var pendingPingReplies: [Data] = []
    public private(set) var pendingSettingsReplies = 0
    public private(set) var lastPeerStreamIdentifier: UInt32 = 0

    public static let maximumHeaderBlockByteCount = 1 * 1_024 * 1_024
    public static let maximumCompletedHeaderBlockCount = 32
    public static let maximumCompletedDataFrameCount = 256
    public static let maximumQueuedDataByteCount = 8 * 1_024 * 1_024
    public private(set) var pendingHeaderBlockStreamIdentifier: UInt32?
    public private(set) var completedHeaderBlocks: [RemoteXPCHTTP2HeaderBlock] = []
    public private(set) var completedDataFrames: [RemoteXPCHTTP2DataFrame] = []
    public private(set) var queuedDataByteCount = 0

    /// One validated, unpadded DATA payload ready for its stream-level consumer.
    public struct RemoteXPCHTTP2DataFrame: Sendable, Equatable {
        public let streamIdentifier: UInt32
        public let payload: Data
        public let endsStream: Bool
    }

    /// Removes the oldest validated DATA payload and releases its queue budget.
    public mutating func takeCompletedDataFrame() -> RemoteXPCHTTP2DataFrame? {
        guard !completedDataFrames.isEmpty else { return nil }
        let frame = completedDataFrames.removeFirst()
        queuedDataByteCount -= frame.payload.count
        return frame
    }

    public init(localInitialStreamWindow: UInt32 = 1_048_576) {
        precondition(localInitialStreamWindow <= 0x7fff_ffff)
        self.flowControl = RemoteXPCHTTP2FlowControl(
            localInitialStreamWindow: Int64(localInitialStreamWindow))
    }

    /// A completed HPACK fragment block, still encoded and ready for a dedicated
    /// HPACK decoder. END_STREAM is carried separately from the header bytes.
    public struct RemoteXPCHTTP2HeaderBlock: Sendable, Equatable {
        public let streamIdentifier: UInt32
        public let fragment: Data
        public let endsStream: Bool
    }

    /// Opens a client request stream and initializes its flow-control windows.
    public mutating func openClientStream(_ identifier: UInt32) throws {
        guard state == .active else { throw ConnectionError.invalidState }
        try streams.sendInitialHeaders(on: identifier, endStream: false)
        try flowControl.openClientStream(identifier)
    }

    /// Sends the request HEADERS state transition after the caller has encoded
    /// and written the corresponding HEADERS/CONTINUATION frames.
    public mutating func markRequestHeadersSent(
        on identifier: UInt32,
        endStream: Bool
    ) throws {
        guard state == .active else { throw ConnectionError.invalidState }
        if endStream {
            try streams.sendEndStream(on: identifier)
        }
    }

    /// A successfully decoded response header block.
    public struct DecodedHeaderBlock: Sendable, Equatable {
        public let streamIdentifier: UInt32
        public let fields: [RemoteXPCHPACKDecoder.HeaderField]
        public let endsStream: Bool
    }

    /// Decodes the oldest complete header block. Compression failure closes
    /// the connection because its dynamic-table state can no longer be trusted.
    public mutating func decodeNextHeaderBlock(
        using decoder: inout RemoteXPCHPACKDecoder
    ) throws -> DecodedHeaderBlock? {
        guard state == .active else { throw ConnectionError.invalidState }
        guard let block = completedHeaderBlocks.first else { return nil }
        do {
            let fields = try decoder.decode(block.fragment)
            completedHeaderBlocks.removeFirst()
            return DecodedHeaderBlock(
                streamIdentifier: block.streamIdentifier,
                fields: fields,
                endsStream: block.endsStream)
        } catch {
            state = .closed
            completedHeaderBlocks.removeAll(keepingCapacity: false)
            throw error
        }
    }

    /// Removes the oldest encoded HPACK block without decoding it.
    public mutating func takeCompletedHeaderBlock() -> RemoteXPCHTTP2HeaderBlock? {
        guard !completedHeaderBlocks.isEmpty else { return nil }
        return completedHeaderBlocks.removeFirst()
    }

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
        appendSetting(0x2, value: 0, to: &payload)  // ENABLE_PUSH = 0
        appendSetting(0x3, value: maximumConcurrentStreams, to: &payload)
        appendSetting(0x4, value: initialWindowSize, to: &payload)
        return RemoteXPCHTTP2Frame(
            type: settingsFrameType, flags: 0, streamIdentifier: 0, payload: payload)
    }

    /// Replenishes local receive credit and returns the matching WINDOW_UPDATE
    /// frame. The caller must write the returned frame before accepting more
    /// bytes against that credit.
    public mutating func makeWindowUpdateFrame(
        streamIdentifier: UInt32,
        byteCount: Int
    ) throws -> RemoteXPCHTTP2Frame {
        let increment = try flowControl.replenishReceiveCredit(
            stream: streamIdentifier, byteCount: byteCount)
        var payload = Data()
        payload.append(UInt8((increment >> 24) & 0xff))
        payload.append(UInt8((increment >> 16) & 0xff))
        payload.append(UInt8((increment >> 8) & 0xff))
        payload.append(UInt8(increment & 0xff))
        return RemoteXPCHTTP2Frame(
            type: Self.windowUpdateFrameType,
            flags: 0,
            streamIdentifier: streamIdentifier,
            payload: payload)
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
    public mutating func takeSettingsAcknowledgement() -> RemoteXPCHTTP2Frame? {
        guard pendingSettingsReplies > 0 else { return nil }
        pendingSettingsReplies -= 1
        return RemoteXPCHTTP2Frame(
            type: Self.settingsFrameType, flags: 0x1, streamIdentifier: 0, payload: Data())
    }

    public mutating func takePingAcknowledgement() -> RemoteXPCHTTP2Frame? {
        guard !pendingPingReplies.isEmpty else { return nil }
        let payload = pendingPingReplies.removeFirst()
        return RemoteXPCHTTP2Frame(
            type: Self.pingFrameType, flags: 0x1, streamIdentifier: 0, payload: payload)
    }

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
        if state == .awaitingPeerSettings, frame.type != Self.settingsFrameType {
            throw ConnectionError.invalidState
        }

        if pendingHeaderBlockStreamIdentifier != nil,
            frame.type != Self.continuationFrameType
        {
            throw ConnectionError.malformedHeaders
        }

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
            try receiveContinuation(frame)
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
        guard pendingSettingsReplies < 16 else { throw ConnectionError.invalidState }
        pendingSettingsReplies += 1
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
        } else {
            guard pendingPingReplies.count < 16 else {
                throw ConnectionError.invalidState
            }
            pendingPingReplies.append(frame.payload)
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
        try flowControl.closeStream(frame.streamIdentifier)
        let removedBytes =
            completedDataFrames
            .filter { $0.streamIdentifier == frame.streamIdentifier }
            .reduce(0) { $0 + $1.payload.count }
        completedDataFrames.removeAll { $0.streamIdentifier == frame.streamIdentifier }
        queuedDataByteCount -= removedBytes
        completedHeaderBlocks.removeAll { $0.streamIdentifier == frame.streamIdentifier }
        if pendingHeaderBlockStreamIdentifier == frame.streamIdentifier {
            pendingHeaderBlockStreamIdentifier = nil
            pendingHeaderBlock.removeAll(keepingCapacity: false)
            pendingHeaderBlockEndsStream = false
        }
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
        guard streams.state(for: frame.streamIdentifier) != nil else {
            throw ConnectionError.invalidStreamIdentifier
        }
        try streams.receiveHeaders(
            on: frame.streamIdentifier, endStream: frame.flags & 0x1 != 0)
        let fragment = Data(frame.payload[offset..<(frame.payload.count - padding)])
        guard fragment.count <= Self.maximumHeaderBlockByteCount else {
            throw ConnectionError.headerBlockTooLarge
        }
        let endsStream = frame.flags & 0x1 != 0
        if frame.flags & 0x4 != 0 {
            guard completedHeaderBlocks.count < Self.maximumCompletedHeaderBlockCount else {
                throw ConnectionError.headerBlockTooLarge
            }
            completedHeaderBlocks.append(
                RemoteXPCHTTP2HeaderBlock(
                    streamIdentifier: frame.streamIdentifier,
                    fragment: fragment,
                    endsStream: endsStream))
        } else {
            pendingHeaderBlockStreamIdentifier = frame.streamIdentifier
            pendingHeaderBlock = fragment
            pendingHeaderBlockEndsStream = endsStream
        }
    }

    private var pendingHeaderBlock = Data()
    private var pendingHeaderBlockEndsStream = false

    private mutating func receiveContinuation(_ frame: RemoteXPCHTTP2Frame) throws {
        guard frame.streamIdentifier != 0,
            frame.flags & 0xfb == 0,
            pendingHeaderBlockStreamIdentifier == frame.streamIdentifier
        else {
            throw ConnectionError.malformedHeaders
        }
        guard frame.payload.count <= Self.maximumHeaderBlockByteCount - pendingHeaderBlock.count else {
            throw ConnectionError.headerBlockTooLarge
        }
        pendingHeaderBlock.append(frame.payload)
        if frame.flags & 0x4 != 0 {
            guard completedHeaderBlocks.count < Self.maximumCompletedHeaderBlockCount else {
                throw ConnectionError.headerBlockTooLarge
            }
            completedHeaderBlocks.append(
                RemoteXPCHTTP2HeaderBlock(
                    streamIdentifier: frame.streamIdentifier,
                    fragment: pendingHeaderBlock,
                    endsStream: pendingHeaderBlockEndsStream))
            pendingHeaderBlockStreamIdentifier = nil
            pendingHeaderBlock.removeAll(keepingCapacity: false)
            pendingHeaderBlockEndsStream = false
        }
    }

    private mutating func receiveData(_ frame: RemoteXPCHTTP2Frame) throws {
        guard frame.streamIdentifier != 0 else {
            throw ConnectionError.invalidStreamIdentifier
        }
        guard frame.flags & 0xf6 == 0 else {
            throw ConnectionError.invalidFlags
        }
        var payloadStart = 0
        var payloadEnd = frame.payload.count
        if frame.flags & 0x8 != 0 {
            guard let first = frame.payload.first else {
                throw ConnectionError.malformedData
            }
            let padding = Int(first)
            guard padding <= frame.payload.count - 1 else {
                throw ConnectionError.malformedData
            }
            payloadStart = 1
            payloadEnd -= padding
        }
        let payload = Data(frame.payload[payloadStart..<payloadEnd])
        guard completedDataFrames.count < Self.maximumCompletedDataFrameCount,
            payload.count <= Self.maximumQueuedDataByteCount - queuedDataByteCount
        else {
            throw ConnectionError.malformedData
        }
        try flowControl.consumeReceiveCredit(
            stream: frame.streamIdentifier, byteCount: frame.payload.count)
        try streams.receiveData(
            on: frame.streamIdentifier, endStream: frame.flags & 0x1 != 0)
        completedDataFrames.append(
            RemoteXPCHTTP2DataFrame(
                streamIdentifier: frame.streamIdentifier,
                payload: payload,
                endsStream: frame.flags & 0x1 != 0))
        queuedDataByteCount += payload.count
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
