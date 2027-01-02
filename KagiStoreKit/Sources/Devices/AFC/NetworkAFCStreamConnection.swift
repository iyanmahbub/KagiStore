//
//  NetworkAFCStreamConnection.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network)
    @preconcurrency import Network

    /// One TCP stream to an AFC service that has already been opened by an
    /// authenticated lockdown/RSDCheckin session.
    ///
    /// This adapter deliberately does not perform pairing, RSDCheckin, service
    /// discovery, or entitlement negotiation. Callers must obtain the endpoint
    /// from an authenticated service catalogue and complete the required check-in
    /// before constructing this stream.
    public final class NetworkAFCStreamConnection: AFCStreamConnection, @unchecked Sendable {
        public enum ConnectionError: Error, Equatable, Sendable {
            case invalidTimeout
            case timedOut
            case notConnected
            case closed
            case invalidReadCount
        }

        private let connection: NWConnection
        private let queue: DispatchQueue
        private let lock = NSLock()
        private var isReady = false
        private var isStarted = false
        private var isClosed = false

        public init(
            host: NWEndpoint.Host,
            port: UInt16,
            queue: DispatchQueue = DispatchQueue(label: "app.kagistore.afc-stream")
        ) throws {
            guard let endpointPort = NWEndpoint.Port(rawValue: port), port != 0 else {
                throw ConnectionError.notConnected
            }
            connection = NWConnection(
                to: .hostPort(host: host, port: endpointPort),
                using: NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
            )
            self.queue = queue
        }

        /// Opens the already-authorized AFC TCP endpoint. A timeout or cancellation
        /// closes the socket; no unauthenticated state is exposed as ready.
        public func connect(timeout: TimeInterval = 12) async throws {
            guard timeout.isFinite, timeout > 0, timeout <= 30 else {
                throw ConnectionError.invalidTimeout
            }
            let mayStart = lock.withLock { () -> Bool in
                guard !isClosed, !isStarted else { return false }
                isStarted = true
                return true
            }
            guard mayStart else { throw ConnectionError.notConnected }

            connection.start(queue: queue)
            do {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await self.waitUntilReady() }
                    group.addTask {
                        try await Task.sleep(for: .seconds(timeout))
                        throw ConnectionError.timedOut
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

        /// Sends one complete AFC packet. AFC callers serialize requests per stream.
        public func send(_ data: Data) async throws {
            let ready = lock.withLock { isReady && !isClosed }
            guard ready else { throw ConnectionError.notConnected }

            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    connection.send(
                        content: data,
                        completion: .contentProcessed { error in
                            if let error {
                                continuation.resume(throwing: error)
                            } else {
                                continuation.resume()
                            }
                        })
                }
            } onCancel: {
                self.close()
            }
        }

        /// Reads exactly the requested byte count with a bounded idle timeout,
        /// preserving AFC packet framing across TCP receive boundaries.
        public func receive(count: Int) async throws -> Data {
            guard count > 0, count <= AFCPacketCodec.maximumPacketLength else {
                throw ConnectionError.invalidReadCount
            }
            let ready = lock.withLock { isReady && !isClosed }
            guard ready else { throw ConnectionError.notConnected }

            return try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask { try await self.receiveExactlyWithoutTimeout(count) }
                group.addTask {
                    try await Task.sleep(for: .seconds(30))
                    throw ConnectionError.timedOut
                }
                do {
                    guard let result = try await group.next() else {
                        throw ConnectionError.closed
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
            var result = Data()
            result.reserveCapacity(count)
            while result.count < count {
                let remaining = count - result.count
                let chunk: Data = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                        connection.receive(
                            minimumIncompleteLength: 1,
                            maximumLength: remaining
                        ) { content, _, isComplete, error in
                            if let error {
                                continuation.resume(throwing: error)
                            } else if let content, !content.isEmpty {
                                continuation.resume(returning: content)
                            } else if isComplete {
                                continuation.resume(throwing: ConnectionError.closed)
                            } else {
                                continuation.resume(throwing: ConnectionError.closed)
                            }
                        }
                    }
                } onCancel: {
                    self.close()
                }
                guard chunk.count <= remaining else {
                    close()
                    throw AFCError.malformedPacket
                }
                result.append(chunk)
            }
            return result
        }

        /// Closes the underlying TCP stream. It is safe to call more than once.
        public func close() {
            let shouldCancel = lock.withLock { () -> Bool in
                guard !isClosed else { return false }
                isClosed = true
                isReady = false
                return true
            }
            guard shouldCancel else { return }
            connection.cancel()
        }

        private func waitUntilReady() async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    connection.stateUpdateHandler = { [weak self] state in
                        guard let self else {
                            continuation.resume(throwing: ConnectionError.closed)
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
                            continuation.resume(throwing: ConnectionError.closed)
                        default:
                            break
                        }
                    }
                }
            } onCancel: {
                self.connection.cancel()
            }
        }

        deinit {
            connection.cancel()
        }
    }
#endif
