//
//  RemotePairingCDTunnelSession.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network) && canImport(Security)

    /// Owns the CDTunnel control handshake on an already authenticated TLS-PSK
    /// stream. A ready session exposes negotiated network parameters and preserves
    /// post-handshake bytes; it does not claim that a packet carrier is connected.
    public actor RemotePairingCDTunnelSession {
        public enum State: Equatable, Sendable {
            case idle
            case handshaking
            case ready
            case failed(String)
            case cancelled
        }

        public enum SessionError: Error, Equatable, Sendable {
            case alreadyStarted
            case notReady
            case cancelled
        }

        private let tunnel: any RemotePairingPSKTunnel
        private var storedState: State = .idle
        private var handshakeClient: RemotePairingCDTunnelHandshakeClient?
        private var negotiatedInfo: RemotePairingCDTunnelInfo?

        public init(tunnel: any RemotePairingPSKTunnel) {
            self.tunnel = tunnel
        }

        public var state: State { storedState }
        public var info: RemotePairingCDTunnelInfo? { negotiatedInfo }
        public var trailingBytes: Data { handshakeClient?.trailingBytes ?? Data() }

        /// Performs only the CDTunnel request/response exchange. The supplied
        /// tunnel must already have completed authenticated TLS-PSK connection.
        public func establish(
            mtu: Int = RemotePairingCDTunnelCodec.defaultMTU,
            timeout: TimeInterval = 10
        ) async throws -> RemotePairingCDTunnelInfo {
            guard storedState == .idle else { throw SessionError.alreadyStarted }
            storedState = .handshaking
            let client = RemotePairingCDTunnelHandshakeClient(tunnel: tunnel)
            handshakeClient = client

            return try await withCheckedThrowingContinuation { continuation in
                client.start(mtu: mtu, timeout: timeout) { [weak self] result in
                    Task {
                        await self?.complete(result, continuation: continuation)
                    }
                }
            }
        }

        /// Cancels a pending handshake and closes its authenticated stream.
        public func cancel() {
            guard storedState == .handshaking || storedState == .idle else { return }
            storedState = .cancelled
            handshakeClient?.cancel()
            if handshakeClient == nil { tunnel.cancel() }
        }

        private func complete(
            _ result: Result<RemotePairingCDTunnelInfo, Error>,
            continuation: CheckedContinuation<RemotePairingCDTunnelInfo, Error>
        ) {
            switch result {
            case .success(let info):
                guard storedState == .handshaking else {
                    continuation.resume(throwing: SessionError.cancelled)
                    return
                }
                negotiatedInfo = info
                storedState = .ready
                continuation.resume(returning: info)
            case .failure(let error):
                if storedState != .cancelled {
                    storedState = .failed(String(describing: error))
                }
                continuation.resume(throwing: error)
            }
        }
    }
#endif
