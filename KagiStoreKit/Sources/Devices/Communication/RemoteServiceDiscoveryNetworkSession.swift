//
//  RemoteServiceDiscoveryNetworkSession.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network)
    @preconcurrency import Network

    /// Minimal exact-byte stream used by the RSD HTTP/2 client. It is intentionally
    /// independent of AFC so the RSD control connection cannot be confused with an
    /// AFC service channel.
    public final class NetworkRemoteXPCByteStream: @unchecked Sendable {
        public enum StreamError: Error, Equatable, Sendable {
            case invalidEndpoint
            case invalidTimeout
            case timedOut
            case notConnected
            case closed
            case invalidReadCount
            case frameTooLarge
        }

        public static let maximumReadByteCount = 16_777_215

        private let connection: NWConnection
        private let queue: DispatchQueue
        private let lock = NSLock()
        private var isReady = false
        private var isStarted = false
        private var isClosed = false

        public init(
            host: String, port: UInt16,
            queue: DispatchQueue = DispatchQueue(label: "app.kagistore.rsd-stream")
        ) throws {
            guard !host.isEmpty, host.utf8.count <= 255, !host.contains("\0"),
                let endpointPort = NWEndpoint.Port(rawValue: port), port != 0
            else { throw StreamError.invalidEndpoint }
            connection = NWConnection(
                to: .hostPort(host: NWEndpoint.Host(host), port: endpointPort),
                using: NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
            )
            self.queue = queue
        }

        public func connect(timeout: TimeInterval = 12) async throws {
            guard timeout.isFinite, timeout > 0, timeout <= 30 else {
                throw StreamError.invalidTimeout
            }
            let mayStart = lock.withLock { () -> Bool in
                guard !isClosed, !isStarted else { return false }
                isStarted = true
                return true
            }
            guard mayStart else { throw StreamError.notConnected }
            connection.start(queue: queue)

            do {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await self.waitUntilReady() }
                    group.addTask {
                        try await Task.sleep(for: .seconds(timeout))
                        throw StreamError.timedOut
                    }
                    do {
                        _ = try await group.next()
                        group.cancelAll()
                    } catch {
                        group.cancelAll()
                        throw error
                    }
                }
            } catch {
                close()
                throw error
            }
        }

        public func send(_ bytes: Data) async throws {
            guard lock.withLock({ isReady && !isClosed }) else {
                throw StreamError.notConnected
            }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    connection.send(
                        content: bytes,
                        completion: .contentProcessed { error in
                            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                        })
                }
            } onCancel: {
                self.close()
            }
        }

        public func receiveExactly(_ count: Int, timeout: TimeInterval = 10) async throws -> Data {
            guard timeout.isFinite, timeout > 0, timeout <= 30 else {
                throw StreamError.invalidTimeout
            }
            return try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask { try await self.receiveExactlyWithoutTimeout(count) }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeout))
                    throw StreamError.timedOut
                }
                do {
                    guard let result = try await group.next() else {
                        throw StreamError.closed
                    }
                    group.cancelAll()
                    return result
                } catch {
                    group.cancelAll()
                    throw error
                }
            }
        }

        private func receiveExactlyWithoutTimeout(_ count: Int) async throws -> Data {
            guard count > 0, count <= Self.maximumReadByteCount else {
                throw StreamError.invalidReadCount
            }
            guard lock.withLock({ isReady && !isClosed }) else {
                throw StreamError.notConnected
            }
            var result = Data()
            result.reserveCapacity(count)
            while result.count < count {
                let remaining = count - result.count
                let part: Data = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                        connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) {
                            content, _, isComplete, error in
                            if let error {
                                continuation.resume(throwing: error)
                            } else if let content, !content.isEmpty {
                                continuation.resume(returning: content)
                            } else if isComplete {
                                continuation.resume(throwing: StreamError.closed)
                            } else {
                                continuation.resume(throwing: StreamError.closed)
                            }
                        }
                    }
                } onCancel: {
                    self.close()
                }
                guard part.count <= remaining else {
                    close()
                    throw StreamError.frameTooLarge
                }
                result.append(part)
            }
            return result
        }

        public func close() {
            let shouldCancel = lock.withLock { () -> Bool in
                guard !isClosed else { return false }
                isClosed = true
                isReady = false
                return true
            }
            if shouldCancel { connection.cancel() }
        }

        private func waitUntilReady() async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    connection.stateUpdateHandler = { [weak self] state in
                        guard let self else {
                            continuation.resume(throwing: StreamError.closed)
                            return
                        }
                        switch state {
                        case .ready:
                            self.connection.stateUpdateHandler = nil
                            self.lock.withLock { self.isReady = true }
                            continuation.resume()
                        case .failed(let error):
                            self.connection.stateUpdateHandler = nil
                            continuation.resume(throwing: error)
                        case .cancelled:
                            self.connection.stateUpdateHandler = nil
                            continuation.resume(throwing: StreamError.closed)
                        default:
                            break
                        }
                    }
                }
            } onCancel: {
                self.connection.cancel()
            }
        }

        deinit { connection.cancel() }
    }

    /// A live RSD session. The control socket is retained for the lifetime of the
    /// session so the caller can bind service operations to the same discovered
    /// device/tunnel generation.
    public final class RemoteServiceDiscoveryNetworkSession: @unchecked Sendable {
        public let endpoint: RemoteServiceDiscoveryEndpoint
        public let catalogue: RemoteServiceDiscoveryCatalogue
        public let deviceUDID: String
        private let stream: NetworkRemoteXPCByteStream
        private let routeAuthorization: RemoteServiceDiscoveryRouteAuthorization?

        fileprivate init(
            endpoint: RemoteServiceDiscoveryEndpoint,
            catalogue: RemoteServiceDiscoveryCatalogue,
            deviceUDID: String,
            stream: NetworkRemoteXPCByteStream,
            routeAuthorization: RemoteServiceDiscoveryRouteAuthorization? = nil
        ) {
            self.endpoint = endpoint
            self.catalogue = catalogue
            self.deviceUDID = deviceUDID
            self.stream = stream
            self.routeAuthorization = routeAuthorization
        }

        /// Revalidates the authenticated packet route before opening any advertised
        /// device service. Sessions created through the public API always carry a lease.
        public func validateRoute() async throws {
            guard let routeAuthorization else {
                throw RemotePairingAuthenticatedCDTunnelLifecycle.LifecycleError.packetRouteNotActive
            }
            try await routeAuthorization.validate()
        }

        public func connectionPlan(for serviceName: String) throws
            -> RemoteServiceDiscoveryConnectionPlan
        {
            try RemoteServiceDiscoveryConnectionPlan.resolve(
                endpoint: endpoint, catalogue: catalogue, serviceName: serviceName,
                routeAuthorization: routeAuthorization
            )
        }

        /// Closes the RSD control socket without changing route ownership.
        public func close() { stream.close() }

        /// Revokes the owning CDTunnel/QUIC packet route as part of provider
        /// teardown. This is separate from close() so synchronous failure cleanup
        /// can still close the socket without pretending async route shutdown ran.
        public func closeAuthenticatedRoute() async {
            await routeAuthorization?.close()
        }

        deinit { stream.close() }
    }

    /// Socket-backed iOS 17+ RSD discovery over an already authenticated and
    /// routable device tunnel. This opens only the RSD TCP control connection; it
    /// does not create or authenticate the underlying RemotePairing/CDTunnel.
    public enum RemoteServiceDiscoveryNetworkClient {
        public enum ClientError: Error, Equatable, Sendable {
            case unexpectedPeerFrame(UInt8)
            case peerClosed
            case handshakeTimedOut
            case invalidHandshakeMessage
            case invalidExpectedDeviceIdentifier
            case missingDeviceIdentifier
            case deviceIdentityMismatch(expected: String, actual: String)
            case invalidDataPadding
            case unsupportedPeerFrameSize(Int)
        }

        public static let defaultRSDPort: UInt16 = 58_783
        public static let handshakeTimeout: Duration = .seconds(10)

        /// Opens RSD only with authority minted by an activated packet-route lifecycle.
        public static func connect(
            using authorization: RemoteServiceDiscoveryRouteAuthorization,
            peerIdentifier: UUID,
            timeout: TimeInterval = 12
        ) async throws -> RemoteServiceDiscoveryNetworkSession {
            try await authorization.validate()
            let session = try await connect(
                endpoint: authorization.endpoint,
                peerIdentifier: peerIdentifier,
                expectedDeviceUDID: authorization.expectedDeviceUDID,
                timeout: timeout,
                routeAuthorization: authorization
            )
            do {
                try await authorization.validate()
                return session
            } catch {
                session.close()
                throw error
            }
        }

        /// Internal transport entry point. External callers must use the opaque
        /// route authorization so a raw endpoint cannot bypass packet-route gating.
        static func connect(
            endpoint: RemoteServiceDiscoveryEndpoint,
            peerIdentifier: UUID,
            expectedDeviceUDID: String,
            timeout: TimeInterval = 12,
            routeAuthorization: RemoteServiceDiscoveryRouteAuthorization? = nil
        ) async throws -> RemoteServiceDiscoveryNetworkSession {
            guard !expectedDeviceUDID.isEmpty, expectedDeviceUDID.utf8.count <= 256,
                expectedDeviceUDID == expectedDeviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
            else { throw ClientError.invalidExpectedDeviceIdentifier }
            let stream = try NetworkRemoteXPCByteStream(
                host: endpoint.host, port: endpoint.port
            )
            do {
                try await stream.connect(timeout: timeout)
                try await stream.send(
                    RemoteXPCHTTP2BootstrapSequence.makeInitialBytes()
                )
                let catalogue = try await withHandshakeTimeout {
                    try await receivePeerSettingsAndAcknowledge(stream)
                    let handshake = try makeDataFrame(
                        streamIdentifier: RemoteXPCHTTP2BootstrapSequence.rootChannel,
                        payload:
                            RemoteServiceDiscoveryNetworkClientHandshake
                            .makeMessage(peerIdentifier: peerIdentifier)
                    )
                    try await stream.send(handshake)
                    return try await receiveCatalogue(stream)
                }
                let deviceUDID = try validateDeviceIdentity(
                    catalogue: catalogue, expectedDeviceUDID: expectedDeviceUDID
                )
                return RemoteServiceDiscoveryNetworkSession(
                    endpoint: endpoint, catalogue: catalogue,
                    deviceUDID: deviceUDID, stream: stream,
                    routeAuthorization: routeAuthorization
                )
            } catch {
                stream.close()
                throw error
            }
        }

        /// Binds the RSD catalogue to the UDID from the already trusted pairing
        /// record. Bonjour/IP/port alone are not an identity assertion.
        public static func validateDeviceIdentity(
            catalogue: RemoteServiceDiscoveryCatalogue,
            expectedDeviceUDID: String
        ) throws -> String {
            guard !expectedDeviceUDID.isEmpty,
                expectedDeviceUDID.utf8.count <= 256,
                expectedDeviceUDID == expectedDeviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
            else { throw ClientError.invalidExpectedDeviceIdentifier }
            guard let actual = catalogue.property(named: "UniqueDeviceID")?.stringValue,
                !actual.isEmpty
            else { throw ClientError.missingDeviceIdentifier }
            guard actual.caseInsensitiveCompare(expectedDeviceUDID) == .orderedSame else {
                throw ClientError.deviceIdentityMismatch(
                    expected: expectedDeviceUDID, actual: actual
                )
            }
            return actual
        }

        private static func withHandshakeTimeout<T: Sendable>(
            operation: @escaping @Sendable () async throws -> T
        ) async throws -> T {
            try await withThrowingTaskGroup(of: T.self) { group in
                group.addTask { try await operation() }
                group.addTask {
                    try await Task.sleep(for: handshakeTimeout)
                    throw ClientError.handshakeTimedOut
                }
                do {
                    guard let result = try await group.next() else {
                        throw ClientError.handshakeTimedOut
                    }
                    group.cancelAll()
                    return result
                } catch {
                    group.cancelAll()
                    throw error
                }
            }
        }

        private static func receivePeerSettingsAndAcknowledge(
            _ stream: NetworkRemoteXPCByteStream
        ) async throws {
            for _ in 0..<64 {
                let frame = try await readFrame(stream)
                switch frame.type {
                case 0x4:
                    guard frame.streamIdentifier == 0 else {
                        throw ClientError.unexpectedPeerFrame(frame.type)
                    }
                    guard let _ = try RemoteXPCHTTP2Settings.decode(frame) else {
                        // Ignore an early ACK; the peer's non-ACK SETTINGS is still required.
                        continue
                    }
                    let ack = RemoteXPCHTTP2Frame(
                        type: 0x4, flags: 0x1, streamIdentifier: 0, payload: Data()
                    )
                    try await stream.send(RemoteXPCHTTP2FrameCodec.encode(ack))
                    return
                case 0x8:
                    let update = try RemoteXPCHTTP2WindowUpdate.decode(frame)
                    guard update.streamIdentifier == 0 else {
                        throw ClientError.unexpectedPeerFrame(frame.type)
                    }
                case 0x6:
                    guard frame.streamIdentifier == 0, frame.payload.count == 8 else {
                        throw ClientError.unexpectedPeerFrame(frame.type)
                    }
                    if frame.flags & 0x1 == 0 {
                        try await stream.send(
                            RemoteXPCHTTP2FrameCodec.encode(
                                RemoteXPCHTTP2Frame(
                                    type: 0x6, flags: 0x1,
                                    streamIdentifier: 0, payload: frame.payload
                                )
                            ))
                    }
                default:
                    throw ClientError.unexpectedPeerFrame(frame.type)
                }
            }
            throw ClientError.handshakeTimedOut
        }

        private static func receiveCatalogue(
            _ stream: NetworkRemoteXPCByteStream
        ) async throws -> RemoteServiceDiscoveryCatalogue {
            var decoder = RemoteXPCMessageStreamDecoder()
            for _ in 0..<512 {
                let frame = try await readFrame(stream)
                switch frame.type {
                case 0x0:
                    guard frame.streamIdentifier == RemoteXPCHTTP2BootstrapSequence.rootChannel else {
                        continue
                    }
                    let payload = try unpaddedDataPayload(frame)
                    try decoder.append(payload)
                    while let envelope = try decoder.nextMessage() {
                        // Empty XPC wrappers are channel-control markers, not peer_info.
                        guard !envelope.body.isEmpty else { continue }
                        let object = try RemoteXPCObjectCodec.decode(envelope.body)
                        guard case .dictionary(let dictionary) = object,
                            dictionary["MessageType"] == .string("Handshake")
                        else { continue }
                        let objectBytes = try RemoteXPCObjectCodec.encode(object)
                        return try RemoteServiceDiscoveryCatalogue.decodeHandshakeObject(objectBytes)
                    }
                case 0x4:
                    guard frame.streamIdentifier == 0 else {
                        throw ClientError.unexpectedPeerFrame(frame.type)
                    }
                    if try RemoteXPCHTTP2Settings.decode(frame) != nil {
                        try await stream.send(
                            RemoteXPCHTTP2FrameCodec.encode(
                                RemoteXPCHTTP2Frame(
                                    type: 0x4, flags: 0x1,
                                    streamIdentifier: 0, payload: Data()
                                )
                            ))
                    }
                case 0x6:
                    guard frame.streamIdentifier == 0, frame.payload.count == 8 else {
                        throw ClientError.unexpectedPeerFrame(frame.type)
                    }
                    if frame.flags & 0x1 == 0 {
                        try await stream.send(
                            RemoteXPCHTTP2FrameCodec.encode(
                                RemoteXPCHTTP2Frame(
                                    type: 0x6, flags: 0x1,
                                    streamIdentifier: 0, payload: frame.payload
                                )
                            ))
                    }
                case 0x7:
                    throw ClientError.peerClosed
                case 0x3:
                    throw ClientError.peerClosed
                default:
                    // SETTINGS/PING are handled above. Other control and extension
                    // frames are not part of the single-message RSD handshake.
                    continue
                }
            }
            throw ClientError.handshakeTimedOut
        }

        private static func readFrame(
            _ stream: NetworkRemoteXPCByteStream
        ) async throws -> RemoteXPCHTTP2Frame {
            let header = try await stream.receiveExactly(9)
            let length =
                (Int(header[0]) << 16)
                | (Int(header[1]) << 8)
                | Int(header[2])
            guard length <= RemoteXPCHTTP2FrameCodec.defaultMaximumFrameSize else {
                throw ClientError.unsupportedPeerFrameSize(length)
            }
            let payload = length == 0 ? Data() : try await stream.receiveExactly(length)
            var frameBytes = header
            frameBytes.append(payload)
            var codec = RemoteXPCHTTP2FrameCodec()
            try codec.append(frameBytes)
            guard let frame = try codec.nextFrame() else {
                throw ClientError.peerClosed
            }
            return frame
        }

        private static func makeDataFrame(streamIdentifier: UInt32, payload: Data) throws -> Data {
            try RemoteXPCHTTP2FrameCodec.encode(
                RemoteXPCHTTP2Frame(
                    type: 0x0, flags: 0,
                    streamIdentifier: streamIdentifier, payload: payload
                )
            )
        }

        private static func unpaddedDataPayload(_ frame: RemoteXPCHTTP2Frame) throws -> Data {
            guard frame.flags & 0x8 != 0 else { return frame.payload }
            guard let padding = frame.payload.first,
                Int(padding) <= frame.payload.count - 1
            else { throw ClientError.invalidDataPadding }
            return Data(frame.payload[1..<(frame.payload.count - Int(padding))])
        }
    }

    /// Small indirection keeps the public client surface focused on the session.
    private enum RemoteServiceDiscoveryNetworkClientHandshake {
        static func makeMessage(peerIdentifier: UUID) throws -> Data {
            try RemoteXPCHTTP2BootstrapSequence.makeDeviceHandshakeMessage(
                peerIdentifier: peerIdentifier
            )
        }
    }
#endif
