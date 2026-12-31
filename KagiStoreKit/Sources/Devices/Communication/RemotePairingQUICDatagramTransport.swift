//
//  RemotePairingQUICDatagramTransport.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network)
    @preconcurrency import Network

    /// Adapts a Network.framework connection that has already been configured as
    /// a QUIC DATAGRAM flow. The connection must not be a QUIC stream or TCP stream.
    public final class RemotePairingQUICDatagramTransport:
        RemotePairingCDTunnelPacketTransport, @unchecked Sendable
    {

        public enum TransportError: Error, Equatable, Sendable {
            case invalidDatagramLimit
            case alreadyStarted
            case notReady
            case connectionClosed
            case timedOut
            case invalidTimeout
            case emptyDatagram
            case datagramTooLarge
        }

        private enum State {
            case idle
            case connecting
            case ready
            case closed
            case failed
        }

        private let connection: NWConnection
        private let queue: DispatchQueue
        private let maximumDatagramSize: Int
        private let lock = NSLock()
        private var state: State = .idle
        private var readyContinuation: CheckedContinuation<Void, Error>?
        private var connectTimeoutWorkItem: DispatchWorkItem?

        /// Inject a connection configured by the caller for QUIC DATAGRAM semantics.
        /// Authentication, ALPN and endpoint selection remain the caller's
        /// responsibility; this adapter never silently substitutes a byte stream.
        public init(
            connection: NWConnection,
            maximumDatagramSize: Int,
            queue: DispatchQueue = DispatchQueue(
                label: "app.kagistore.remote-pairing.quic-datagrams",
                qos: .userInitiated
            )
        ) throws {
            guard (1_280...65_507).contains(maximumDatagramSize) else {
                throw TransportError.invalidDatagramLimit
            }
            self.connection = connection
            self.maximumDatagramSize = maximumDatagramSize
            self.queue = queue
        }

        public func connect(timeout: TimeInterval = 12) async throws {
            guard timeout.isFinite, timeout > 0, timeout <= 60 else {
                throw TransportError.invalidTimeout
            }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Void, Error>) in
                    let timeoutWork = lock.withLock { () -> DispatchWorkItem? in
                        guard state == .idle else { return nil }
                        state = .connecting
                        readyContinuation = continuation
                        let work = DispatchWorkItem { [weak self] in
                            guard let self else { return }
                            let pending = self.lock.withLock {
                                () -> CheckedContinuation<Void, Error>? in
                                guard self.state == .connecting else { return nil }
                                self.state = .failed
                                let continuation = self.readyContinuation
                                self.readyContinuation = nil
                                self.connectTimeoutWorkItem = nil
                                return continuation
                            }
                            self.connection.cancel()
                            pending?.resume(throwing: TransportError.timedOut)
                        }
                        connectTimeoutWorkItem = work
                        return work
                    }
                    guard let timeoutWork else {
                        continuation.resume(throwing: TransportError.alreadyStarted)
                        return
                    }
                    queue.asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
                    connection.stateUpdateHandler = { [weak self] newState in
                        self?.handle(newState)
                    }
                    connection.start(queue: queue)
                }
            } onCancel: {
                Task { await self.close() }
            }
        }

        public func sendPacket(_ packet: Data) async throws {
            guard !packet.isEmpty else { throw TransportError.emptyDatagram }
            guard packet.count <= maximumDatagramSize else {
                throw TransportError.datagramTooLarge
            }
            let isReady = lock.withLock { state == .ready }
            guard isReady else { throw TransportError.notReady }

            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Void, Error>) in
                    connection.send(
                        content: packet,
                        contentContext: .defaultMessage,
                        isComplete: true,
                        completion: .contentProcessed { error in
                            if let error {
                                continuation.resume(throwing: error)
                            } else {
                                continuation.resume()
                            }
                        }
                    )
                }
            } onCancel: {
                Task { await self.close() }
            }
        }

        public func receivePacket() async throws -> Data? {
            let isReady = lock.withLock { state == .ready }
            guard isReady else { throw TransportError.notReady }

            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Data?, Error>) in
                    connection.receiveMessage { content, _, isComplete, error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else if let content, !content.isEmpty {
                            guard content.count <= self.maximumDatagramSize else {
                                continuation.resume(throwing: TransportError.datagramTooLarge)
                                return
                            }
                            continuation.resume(returning: content)
                        } else if isComplete {
                            continuation.resume(returning: nil)
                        } else {
                            continuation.resume(throwing: TransportError.emptyDatagram)
                        }
                    }
                }
            } onCancel: {
                Task { await self.close() }
            }
        }

        public func close() async {
            let result = lock.withLock {
                () -> (shouldClose: Bool, continuation: CheckedContinuation<Void, Error>?) in
                guard state != .closed else { return (false, nil) }
                state = .closed
                connectTimeoutWorkItem?.cancel()
                connectTimeoutWorkItem = nil
                let continuation = readyContinuation
                readyContinuation = nil
                return (true, continuation)
            }
            guard result.shouldClose else { return }
            connection.cancel()
            result.continuation?.resume(throwing: TransportError.connectionClosed)
        }

        private func handle(_ newState: NWConnection.State) {
            lock.lock()
            guard state == .connecting else {
                lock.unlock()
                return
            }
            switch newState {
            case .ready:
                state = .ready
                connectTimeoutWorkItem?.cancel()
                connectTimeoutWorkItem = nil
                let continuation = readyContinuation
                readyContinuation = nil
                lock.unlock()
                continuation?.resume()
            case .failed:
                state = .failed
                connectTimeoutWorkItem?.cancel()
                connectTimeoutWorkItem = nil
                let continuation = readyContinuation
                readyContinuation = nil
                lock.unlock()
                continuation?.resume(throwing: TransportError.connectionClosed)
            case .cancelled:
                state = .closed
                connectTimeoutWorkItem?.cancel()
                connectTimeoutWorkItem = nil
                let continuation = readyContinuation
                readyContinuation = nil
                lock.unlock()
                continuation?.resume(throwing: TransportError.connectionClosed)
            default:
                lock.unlock()
            }
        }
    }
#endif
