//
//  RemotePairingTunnelSession.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network) && canImport(Security)
    import Network

    /// The listener-negotiation seam used by the authenticated tunnel coordinator.
    public protocol RemotePairingTunnelListenerNegotiating: AnyObject, Sendable {
        var listenerResponse: RemotePairingTunnelListenerResponse? { get }
        func start(
            after pairVerifySession: RemotePairingPairVerifySession,
            timeout: TimeInterval,
            completion: @escaping @Sendable (Result<UInt16, Error>) -> Void
        )
        func cancel()
    }

    extension RemotePairingTunnelListenerNegotiator: RemotePairingTunnelListenerNegotiating {}

    /// The TLS-PSK byte stream exposed after the negotiated listener authenticates.
    public protocol RemotePairingPSKTunnel: AnyObject, Sendable {
        func connect(
            timeout: TimeInterval,
            completion: @escaping @Sendable (Result<Void, Error>) -> Void
        )
        func send(_ data: Data, completion: @escaping @Sendable (Result<Void, Error>) -> Void)
        func receive(
            maximumLength: Int,
            completion: @escaping @Sendable (Result<Data, Error>) -> Void
        )
        func cancel()
    }

    extension RemotePairingTLSPSKTunnel: RemotePairingPSKTunnel {}

    /// Owns the verified Pair-Verify → createListener → TLS-PSK lifecycle.
    ///
    /// A ready session means only that the listener accepted the Pair-Verify PSK and
    /// the TLS 1.2 channel is established. It does not claim RSD service discovery,
    /// InstallationProxy support, or app-install capability.
    public final class RemotePairingTunnelSession: @unchecked Sendable {
        public enum State: Equatable, Sendable {
            case idle
            case negotiatingListener
            case connectingTLS
            case ready(port: UInt16)
            case failed(String)
            case cancelled
        }

        public enum SessionError: Error, Equatable, Sendable {
            case invalidPairVerifySession
            case invalidTimeout
            case alreadyStarted
            case notConnected
            case cancelled
        }

        public typealias Completion = @Sendable (Result<Void, Error>) -> Void
        public typealias TunnelFactory = @Sendable (
            NWEndpoint.Host, UInt16, Data
        ) throws -> any RemotePairingPSKTunnel

        private let lock = NSLock()
        private let pairVerifySession: RemotePairingPairVerifySession
        private let host: NWEndpoint.Host
        private let negotiator: any RemotePairingTunnelListenerNegotiating
        private let tunnelFactory: TunnelFactory
        private var storedState: State = .idle
        private var sharedSecret: Data?
        private var tunnel: (any RemotePairingPSKTunnel)?
        private var completion: Completion?

        public init(
            pairVerifySession: RemotePairingPairVerifySession,
            host: NWEndpoint.Host,
            negotiator: any RemotePairingTunnelListenerNegotiating,
            tunnelFactory: @escaping TunnelFactory = { host, port, secret in
                try RemotePairingTLSPSKTunnel(
                    host: host, port: port, pairVerifySharedSecret: secret)
            }
        ) {
            self.pairVerifySession = pairVerifySession
            self.host = host
            self.negotiator = negotiator
            self.tunnelFactory = tunnelFactory
        }

        public var listenerResponse: RemotePairingTunnelListenerResponse? {
            negotiator.listenerResponse
        }

        public var state: State {
            lock.lock()
            defer { lock.unlock() }
            return storedState
        }

        /// Starts listener negotiation, then connects the TLS-PSK tunnel to its port.
        /// Both stages are bounded independently by their underlying transports.
        public func connect(
            listenerTimeout: TimeInterval = 12,
            tlsTimeout: TimeInterval = 12,
            completion: @escaping Completion
        ) {
            lock.lock()
            guard storedState == .idle else {
                lock.unlock()
                completion(.failure(SessionError.alreadyStarted))
                return
            }
            guard listenerTimeout.isFinite, listenerTimeout > 0, listenerTimeout <= 30,
                tlsTimeout.isFinite, tlsTimeout > 0, tlsTimeout <= 30
            else {
                storedState = .failed(String(describing: SessionError.invalidTimeout))
                lock.unlock()
                completion(.failure(SessionError.invalidTimeout))
                return
            }
            guard pairVerifySession.state == .verified,
                let secret = pairVerifySession.authenticatedSharedSecret,
                secret.count == 32
            else {
                storedState = .failed(String(describing: SessionError.invalidPairVerifySession))
                lock.unlock()
                completion(.failure(SessionError.invalidPairVerifySession))
                return
            }
            storedState = .negotiatingListener
            sharedSecret = secret
            self.completion = completion
            lock.unlock()

            negotiator.start(after: pairVerifySession, timeout: listenerTimeout) { [weak self] result in
                self?.listenerNegotiated(result, tlsTimeout: tlsTimeout)
            }
        }

        /// Cancels either stage and closes the underlying transports.
        public func cancel() {
            lock.lock()
            guard storedState != .cancelled else {
                lock.unlock()
                return
            }
            storedState = .cancelled
            let callback = completion
            completion = nil
            let activeTunnel = tunnel
            tunnel = nil
            sharedSecret = nil
            lock.unlock()

            negotiator.cancel()
            activeTunnel?.cancel()
            callback?(.failure(SessionError.cancelled))
        }

        public func send(_ data: Data, completion: @escaping Completion) {
            lock.lock()
            let activeTunnel = tunnel
            let ready: Bool
            if case .ready = storedState { ready = true } else { ready = false }
            lock.unlock()
            guard ready, let activeTunnel else {
                completion(.failure(SessionError.notConnected))
                return
            }
            activeTunnel.send(data, completion: completion)
        }

        public func receive(
            maximumLength: Int = RemotePairingTLSPSKTunnel.maximumReadByteCount,
            completion: @escaping @Sendable (Result<Data, Error>) -> Void
        ) {
            lock.lock()
            let activeTunnel = tunnel
            let ready: Bool
            if case .ready = storedState { ready = true } else { ready = false }
            lock.unlock()
            guard ready, let activeTunnel else {
                completion(.failure(SessionError.notConnected))
                return
            }
            activeTunnel.receive(maximumLength: maximumLength, completion: completion)
        }

        private func listenerNegotiated(
            _ result: Result<UInt16, Error>,
            tlsTimeout: TimeInterval
        ) {
            switch result {
            case .failure(let error):
                fail(error, cancelNegotiator: true)
            case .success(let port):
                lock.lock()
                guard storedState == .negotiatingListener, let secret = sharedSecret else {
                    lock.unlock()
                    return
                }
                lock.unlock()

                let newTunnel: any RemotePairingPSKTunnel
                do {
                    newTunnel = try tunnelFactory(host, port, secret)
                } catch {
                    fail(error, cancelNegotiator: true)
                    return
                }

                lock.lock()
                guard storedState == .negotiatingListener else {
                    lock.unlock()
                    newTunnel.cancel()
                    return
                }
                tunnel = newTunnel
                storedState = .connectingTLS
                lock.unlock()

                newTunnel.connect(timeout: tlsTimeout) { [weak self] result in
                    self?.tlsConnected(result, port: port)
                }
            }
        }

        private func tlsConnected(_ result: Result<Void, Error>, port: UInt16) {
            switch result {
            case .success:
                lock.lock()
                guard storedState == .connectingTLS else {
                    lock.unlock()
                    return
                }
                storedState = .ready(port: port)
                let callback = completion
                completion = nil
                sharedSecret = nil
                lock.unlock()
                callback?(.success(()))
            case .failure(let error):
                fail(error, cancelNegotiator: true)
            }
        }

        private func fail(_ error: Error, cancelNegotiator: Bool) {
            lock.lock()
            guard storedState != .cancelled else {
                lock.unlock()
                return
            }
            if case .ready = storedState {
                lock.unlock()
                return
            }
            storedState = .failed(String(describing: error))
            let callback = completion
            completion = nil
            let activeTunnel = tunnel
            tunnel = nil
            sharedSecret = nil
            lock.unlock()

            if cancelNegotiator { negotiator.cancel() }
            activeTunnel?.cancel()
            callback?(.failure(error))
        }
    }
#endif
