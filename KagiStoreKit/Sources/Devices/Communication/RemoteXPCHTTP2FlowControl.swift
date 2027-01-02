//
//  RemoteXPCHTTP2FlowControl.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// RFC 7540 flow-control accounting for the RSD HTTP/2 carrier.
///
/// This type deliberately owns only connection/stream windows and SETTINGS
/// deltas. It does not decode HPACK or claim to implement the HTTP/2 stream
/// state machine. Callers must feed it validated frames in wire order.
public struct RemoteXPCHTTP2FlowControl: Sendable, Equatable {
    public enum FlowError: Error, Equatable, Sendable {
        case invalidInitialWindowSize
        case invalidWindowIncrement
        case windowOverflow
        case flowControlViolation
        case unknownStream(UInt32)
        case duplicateStream(UInt32)
        case invalidStreamIdentifier
        case dataFrameOnClosedStream
    }

    public static let defaultWindowSize: Int64 = 65_535
    public static let maximumWindowSize: Int64 = 0x7fff_ffff

    public private(set) var connectionSendWindow: Int64 = defaultWindowSize
    public private(set) var connectionReceiveWindow: Int64 = defaultWindowSize
    public private(set) var peerInitialStreamWindow: Int64 = defaultWindowSize
    public private(set) var localInitialStreamWindow: Int64 = defaultWindowSize
    public private(set) var peerMaximumFrameSize: Int = RemoteXPCHTTP2FrameCodec.defaultMaximumFrameSize
    public private(set) var localMaximumFrameSize: Int = RemoteXPCHTTP2FrameCodec.defaultMaximumFrameSize

    private var streams: [UInt32: StreamWindow] = [:]

    private struct StreamWindow: Sendable, Equatable {
        var send: Int64
        var receive: Int64
        var closed = false
    }

    public init(localInitialStreamWindow: Int64 = defaultWindowSize) {
        precondition((0...Self.maximumWindowSize).contains(localInitialStreamWindow))
        self.localInitialStreamWindow = localInitialStreamWindow
    }

    /// Registers a new locally initiated odd-numbered client stream.
    public mutating func openClientStream(_ identifier: UInt32) throws {
        guard identifier > 0, identifier <= 0x7fff_ffff, identifier & 1 == 1 else {
            throw FlowError.invalidStreamIdentifier
        }
        guard streams[identifier] == nil else { throw FlowError.duplicateStream(identifier) }
        streams[identifier] = StreamWindow(
            send: peerInitialStreamWindow,
            receive: localInitialStreamWindow
        )
    }

    /// Applies peer SETTINGS. INITIAL_WINDOW_SIZE changes are deltas applied
    /// to every active stream; a negative send window is legal until WINDOW_UPDATE.
    public mutating func applyPeerSettings(_ settings: RemoteXPCHTTP2Settings) throws {
        if let value = settings.initialWindowSize {
            let next = Int64(value)
            guard next <= Self.maximumWindowSize else {
                throw FlowError.invalidInitialWindowSize
            }
            let delta = next - peerInitialStreamWindow
            for identifier in Array(streams.keys) {
                guard var stream = streams[identifier] else { continue }
                let adjusted = stream.send + delta
                guard adjusted <= Self.maximumWindowSize else { throw FlowError.windowOverflow }
                stream.send = adjusted
                streams[identifier] = stream
            }
            peerInitialStreamWindow = next
        }
        if let value = settings.maximumFrameSize {
            peerMaximumFrameSize = Int(value)
        }
    }

    /// Records a DATA payload sent by the client. Padding counts toward HTTP/2
    /// flow control, so callers pass the complete DATA payload length.
    public mutating func consumeSendCredit(stream identifier: UInt32, byteCount: Int) throws {
        guard byteCount >= 0, byteCount <= peerMaximumFrameSize else {
            throw FlowError.flowControlViolation
        }
        guard var stream = streams[identifier], !stream.closed else {
            throw FlowError.unknownStream(identifier)
        }
        guard Int64(byteCount) <= connectionSendWindow,
            Int64(byteCount) <= stream.send
        else {
            throw FlowError.flowControlViolation
        }
        connectionSendWindow -= Int64(byteCount)
        stream.send -= Int64(byteCount)
        streams[identifier] = stream
    }

    /// Records a DATA payload received from the peer.
    public mutating func consumeReceiveCredit(stream identifier: UInt32, byteCount: Int) throws {
        guard byteCount >= 0, byteCount <= localMaximumFrameSize else {
            throw FlowError.flowControlViolation
        }
        guard var stream = streams[identifier], !stream.closed else {
            throw FlowError.dataFrameOnClosedStream
        }
        guard Int64(byteCount) <= connectionReceiveWindow,
            Int64(byteCount) <= stream.receive
        else {
            throw FlowError.flowControlViolation
        }
        connectionReceiveWindow -= Int64(byteCount)
        stream.receive -= Int64(byteCount)
        streams[identifier] = stream
    }

    /// Applies a validated WINDOW_UPDATE to the appropriate send window.
    public mutating func applyWindowUpdate(_ update: RemoteXPCHTTP2WindowUpdate) throws {
        let increment = Int64(update.increment)
        if update.streamIdentifier == 0 {
            let next = connectionSendWindow + increment
            guard next <= Self.maximumWindowSize else { throw FlowError.windowOverflow }
            connectionSendWindow = next
            return
        }
        guard var stream = streams[update.streamIdentifier], !stream.closed else {
            throw FlowError.unknownStream(update.streamIdentifier)
        }
        let next = stream.send + increment
        guard next <= Self.maximumWindowSize else { throw FlowError.windowOverflow }
        stream.send = next
        streams[update.streamIdentifier] = stream
    }

    /// The local endpoint increases its receive credit after consuming bytes.
    /// The returned increment is suitable for a WINDOW_UPDATE frame.
    public mutating func replenishReceiveCredit(
        stream identifier: UInt32,
        byteCount: Int
    ) throws -> UInt32 {
        guard byteCount > 0, byteCount <= Int(Self.maximumWindowSize) else {
            throw FlowError.invalidWindowIncrement
        }
        let increment = Int64(byteCount)
        if identifier == 0 {
            let next = connectionReceiveWindow + increment
            guard next <= Self.maximumWindowSize else { throw FlowError.windowOverflow }
            connectionReceiveWindow = next
            return UInt32(byteCount)
        }
        guard var stream = streams[identifier], !stream.closed else {
            throw FlowError.unknownStream(identifier)
        }
        let next = stream.receive + increment
        guard next <= Self.maximumWindowSize else { throw FlowError.windowOverflow }
        stream.receive = next
        streams[identifier] = stream
        return UInt32(byteCount)
    }

    public mutating func closeStream(_ identifier: UInt32) throws {
        guard var stream = streams[identifier] else { throw FlowError.unknownStream(identifier) }
        stream.closed = true
        streams[identifier] = stream
    }

    public func sendWindow(for identifier: UInt32) -> Int64? {
        streams[identifier]?.send
    }

    public func receiveWindow(for identifier: UInt32) -> Int64? {
        streams[identifier]?.receive
    }
}
