//
//  RemoteXPCHTTP2StreamState.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Client-side HTTP/2 stream lifecycle for RSD request/response streams.
///
/// HPACK decoding and header semantics remain outside this state machine. The
/// caller must validate frame structure first and invoke these transitions in
/// the order frames arrive on the connection.
public struct RemoteXPCHTTP2StreamState: Sendable, Equatable {
    public enum StreamError: Error, Equatable, Sendable {
        case invalidClientStreamIdentifier
        case streamAlreadyExists(UInt32)
        case unknownStream(UInt32)
        case invalidTransition(UInt32)
        case maximumConcurrentStreamsReached
    }

    public enum State: String, Sendable, Equatable {
        case open
        case halfClosedLocal
        case halfClosedRemote
        case closed
    }

    public static let clientConnectionPreface = Data(
        "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8
    )

    private var streams: [UInt32: State] = [:]
    private var receivedResponseHeaders: Set<UInt32> = []
    private var highestClientStreamIdentifier: UInt32 = 0
    public private(set) var maximumConcurrentStreams: UInt32 = UInt32.max

    public init() {}

    public var activeStreamCount: Int {
        streams.values.filter { $0 != .closed }.count
    }

    public func state(for identifier: UInt32) -> State? {
        streams[identifier]
    }

    public mutating func applyPeerMaximumConcurrentStreams(_ maximum: UInt32) {
        maximumConcurrentStreams = maximum
    }

    /// A client stream becomes open when the request HEADERS are sent.
    public mutating func sendInitialHeaders(
        on identifier: UInt32,
        endStream: Bool
    ) throws {
        guard identifier > 0, identifier <= 0x7fff_ffff,
            identifier & 1 == 1,
            identifier > highestClientStreamIdentifier
        else {
            throw StreamError.invalidClientStreamIdentifier
        }
        guard streams[identifier] == nil else {
            throw StreamError.streamAlreadyExists(identifier)
        }
        guard UInt32(activeStreamCount) < maximumConcurrentStreams else {
            throw StreamError.maximumConcurrentStreamsReached
        }
        highestClientStreamIdentifier = identifier
        streams[identifier] = endStream ? .halfClosedLocal : .open
    }

    /// Applies response HEADERS or trailing HEADERS from the peer.
    public mutating func receiveHeaders(
        on identifier: UInt32,
        endStream: Bool
    ) throws {
        guard let current = streams[identifier] else {
            throw StreamError.unknownStream(identifier)
        }
        switch current {
        case .open:
            if endStream { streams[identifier] = .halfClosedRemote }
        case .halfClosedLocal:
            if endStream { streams[identifier] = .closed }
        case .halfClosedRemote, .closed:
            throw StreamError.invalidTransition(identifier)
        }
        receivedResponseHeaders.insert(identifier)
    }

    /// Applies a DATA frame received from the peer. The caller separately
    /// charges its complete payload length to HTTP/2 flow control.
    public mutating func receiveData(
        on identifier: UInt32,
        endStream: Bool
    ) throws {
        guard let current = streams[identifier] else {
            throw StreamError.unknownStream(identifier)
        }
        guard receivedResponseHeaders.contains(identifier) else {
            throw StreamError.invalidTransition(identifier)
        }
        switch current {
        case .open:
            if endStream { streams[identifier] = .halfClosedRemote }
        case .halfClosedLocal:
            if endStream { streams[identifier] = .closed }
        case .halfClosedRemote, .closed:
            throw StreamError.invalidTransition(identifier)
        }
    }

    /// Applies a locally sent DATA or trailing HEADERS END_STREAM.
    public mutating func sendEndStream(on identifier: UInt32) throws {
        guard let current = streams[identifier] else {
            throw StreamError.unknownStream(identifier)
        }
        switch current {
        case .open:
            streams[identifier] = .halfClosedLocal
        case .halfClosedRemote:
            streams[identifier] = .closed
        case .halfClosedLocal, .closed:
            throw StreamError.invalidTransition(identifier)
        }
    }

    /// RST_STREAM closes an active stream from either direction.
    public mutating func reset(_ identifier: UInt32) throws {
        guard let current = streams[identifier] else {
            throw StreamError.unknownStream(identifier)
        }
        guard current != .closed else {
            throw StreamError.invalidTransition(identifier)
        }
        streams[identifier] = .closed
    }
}
