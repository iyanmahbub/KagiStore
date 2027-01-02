//
//  RemotePairingAuthenticatedCDTunnelLifecycle.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network) && canImport(Security)
    import Network

    /// Adapts the verified Pair-Verify → createListener → TLS-PSK session to the
    /// byte-stream contract consumed by the CDTunnel handshake client.
    private final class RemotePairingTunnelSessionStreamAdapter: RemotePairingPSKTunnel, @unchecked Sendable {
        private let session: RemotePairingTunnelSession

        init(session: RemotePairingTunnelSession) {
            self.session = session
        }

        func connect(
            timeout: TimeInterval,
            completion: @escaping @Sendable (Result<Void, Error>) -> Void
        ) {
            session.connect(
                listenerTimeout: timeout,
                tlsTimeout: timeout,
                completion: completion
            )
        }

        func send(_ data: Data, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
            session.send(data, completion: completion)
        }

        func receive(
            maximumLength: Int,
            completion: @escaping @Sendable (Result<Data, Error>) -> Void
        ) {
            session.receive(maximumLength: maximumLength, completion: completion)
        }

        func cancel() {
            session.cancel()
        }
    }

    /// Owns the sequential authenticated RPPairing tunnel and CDTunnel control
    /// handshake. A successful result provides the negotiated RSD endpoint only;
    /// callers must still establish the protocol-required packet route before
    /// opening RSD or advertising any installation capability.
    public actor RemotePairingAuthenticatedCDTunnelLifecycle {
        public enum State: Equatable, Sendable {
            case idle
            case openingAuthenticatedTunnel
            case negotiatingCDTunnel
            case readyForPacketRoute
            case activatingPacketRoute
            case ready
            case failed(String)
            case cancelled
        }

        public enum LifecycleError: Error, Equatable, Sendable {
            case alreadyStarted
            case invalidTimeout
            case cancelled
            case tunnelDidNotBecomeReady
            case missingNegotiatedParameters
            case packetRouteAlreadyActivated
            case packetRouteNotActive
        }

        private let tunnelSession: RemotePairingTunnelSession
        private let streamAdapter: RemotePairingTunnelSessionStreamAdapter
        private let cdtunnelSession: RemotePairingCDTunnelSession
        private var storedState: State = .idle
        private var storedInfo: RemotePairingCDTunnelInfo?
        private var activePacketRoute: (any RemotePairingCDTunnelPacketRoute)?

        public init(
            pairVerifySession: RemotePairingPairVerifySession,
            controlHost: NWEndpoint.Host,
            listenerNegotiator: any RemotePairingTunnelListenerNegotiating,
            tunnelFactory: @escaping RemotePairingTunnelSession.TunnelFactory = { host, port, secret in
                try RemotePairingTLSPSKTunnel(
                    host: host,
                    port: port,
                    pairVerifySharedSecret: secret
                )
            }
        ) {
            let tunnel = RemotePairingTunnelSession(
                pairVerifySession: pairVerifySession,
                host: controlHost,
                negotiator: listenerNegotiator,
                tunnelFactory: tunnelFactory
            )
            tunnelSession = tunnel
            let adapter = RemotePairingTunnelSessionStreamAdapter(session: tunnel)
            streamAdapter = adapter
            cdtunnelSession = RemotePairingCDTunnelSession(tunnel: adapter)
        }

        public var state: State { storedState }
        public var negotiatedInfo: RemotePairingCDTunnelInfo? { storedInfo }

        /// Completes the authenticated TLS-PSK tunnel first, then performs the
        /// CDTunnel reliable-stream handshake on that exact TLS connection.
        public func establish(
            listenerTimeout: TimeInterval = 12,
            tlsTimeout: TimeInterval = 12,
            cdtunnelTimeout: TimeInterval = 10,
            mtu: Int = RemotePairingCDTunnelCodec.defaultMTU
        ) async throws -> RemotePairingCDTunnelInfo {
            guard storedState == .idle else { throw LifecycleError.alreadyStarted }
            guard listenerTimeout.isFinite, listenerTimeout > 0, listenerTimeout <= 30,
                tlsTimeout.isFinite, tlsTimeout > 0, tlsTimeout <= 30,
                cdtunnelTimeout.isFinite, cdtunnelTimeout > 0, cdtunnelTimeout <= 30
            else { throw LifecycleError.invalidTimeout }

            storedState = .openingAuthenticatedTunnel
            do {
                let info = try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    try await withCheckedThrowingContinuation { continuation in
                        tunnelSession.connect(
                            listenerTimeout: listenerTimeout,
                            tlsTimeout: tlsTimeout
                        ) { result in
                            continuation.resume(with: result)
                        }
                    }
                    guard case .ready = tunnelSession.state else {
                        throw LifecycleError.tunnelDidNotBecomeReady
                    }
                    storedState = .negotiatingCDTunnel
                    let negotiated = try await cdtunnelSession.establish(
                        mtu: mtu,
                        timeout: cdtunnelTimeout
                    )
                    try Task.checkCancellation()
                    return negotiated
                } onCancel: {
                    Task { await self.cancel() }
                }
                storedInfo = info
                storedState = .readyForPacketRoute
                return info
            } catch {
                if storedState != .cancelled {
                    storedState = .failed(String(describing: error))
                }
                tunnelSession.cancel()
                throw error
            }
        }

        /// Activates the host packet interface and packet-preserving carrier.
        /// RSD endpoints remain inaccessible until this operation succeeds.
        public func activatePacketRoute(
            using route: any RemotePairingCDTunnelPacketRoute
        ) async throws {
            guard storedState == .readyForPacketRoute, let storedInfo else {
                if storedState == .ready || storedState == .activatingPacketRoute {
                    throw LifecycleError.packetRouteAlreadyActivated
                }
                throw LifecycleError.missingNegotiatedParameters
            }
            storedState = .activatingPacketRoute
            activePacketRoute = route
            do {
                try await route.activate(using: storedInfo)
                let routeIsActive = await route.isActive()
                guard storedState == .activatingPacketRoute else {
                    await route.close()
                    throw LifecycleError.cancelled
                }
                guard routeIsActive else {
                    throw LifecycleError.packetRouteNotActive
                }
                storedState = .ready
            } catch {
                if storedState != .cancelled {
                    storedState = .failed(String(describing: error))
                }
                activePacketRoute = nil
                await route.close()
                tunnelSession.cancel()
                self.storedInfo = nil
                throw error
            }
        }

        /// Cancels both the listener/TLS lifecycle and any pending CDTunnel
        /// handshake. Cancellation never leaves a partially authenticated stream.
        public func cancel() async {
            guard storedState != .cancelled else { return }
            storedState = .cancelled
            await cdtunnelSession.cancel()
            await activePacketRoute?.close()
            activePacketRoute = nil
            tunnelSession.cancel()
            storedInfo = nil
        }

        /// Closes the authenticated control stream after its owner has finished.
        public func close() async {
            await cancel()
        }

        /// Validates a previously minted route token against the current lifecycle.
        /// Cancellation or route failure revokes every outstanding token.
        func validateRSDRouteAuthorization() async throws {
            guard storedState == .ready, let route = activePacketRoute else {
                throw LifecycleError.packetRouteNotActive
            }
            let routeIsActive = await route.isActive()
            guard storedState == .ready else {
                throw LifecycleError.packetRouteNotActive
            }
            guard routeIsActive else {
                storedState = .failed("packet route is no longer active")
                activePacketRoute = nil
                storedInfo = nil
                await route.close()
                tunnelSession.cancel()
                throw LifecycleError.packetRouteNotActive
            }
        }

        /// Mints the only public RSD connection authority after packet-route
        /// activation. The RSD handshake still verifies this UDID against peer_info.
        public func makeRSDRouteAuthorization(
            expectedDeviceUDID: String
        ) async throws -> RemoteServiceDiscoveryRouteAuthorization {
            guard storedState == .ready, let storedInfo else {
                throw LifecycleError.missingNegotiatedParameters
            }
            try await validateRSDRouteAuthorization()
            let identifier = expectedDeviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !identifier.isEmpty, identifier.utf8.count <= 256,
                identifier == expectedDeviceUDID, !identifier.contains("\0")
            else {
                throw RemoteServiceDiscoveryNetworkClient.ClientError.invalidExpectedDeviceIdentifier
            }
            return RemoteServiceDiscoveryRouteAuthorization(
                endpoint: try RemoteServiceDiscoveryEndpoint(cdtunnelInfo: storedInfo),
                expectedDeviceUDID: identifier,
                lifecycle: self
            )
        }

        /// Internal diagnostic accessor retained for module tests.
        func negotiatedRSDEndpoint() throws -> RemoteServiceDiscoveryEndpoint {
            guard storedState == .ready, let storedInfo else {
                throw LifecycleError.missingNegotiatedParameters
            }
            return try RemoteServiceDiscoveryEndpoint(cdtunnelInfo: storedInfo)
        }
    }
#endif
