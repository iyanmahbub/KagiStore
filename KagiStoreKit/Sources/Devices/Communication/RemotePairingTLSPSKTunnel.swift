//
//  RemotePairingTLSPSKTunnel.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network) && canImport(Security)
    @preconcurrency import Network
    import Security

    /// TLS 1.2 PSK carrier for the TCP listener negotiated by RPPairing.
    /// The connection becomes ready only after Network.framework completes TLS.
    /// No plaintext mode or certificate-based fallback is provided.
    public final class RemotePairingTLSPSKTunnel: @unchecked Sendable {
        public enum State: Equatable, Sendable {
            case idle
            case connecting
            case ready
            case failed(String)
            case cancelled
        }

        public enum TunnelError: Error, Equatable, Sendable {
            case invalidPort
            case invalidPreSharedKey
            case alreadyStarted
            case notConnected
            case timedOut
            case closed
            case emptyReceive
            case invalidReadLength
        }

        public typealias Completion = @Sendable (Result<Void, Error>) -> Void
        public typealias DataCompletion = @Sendable (Result<Data, Error>) -> Void

        /// Cipher suites seen in the raw RPPairing implementation references:
        /// 0x00AF = TLS_PSK_WITH_AES_256_CBC_SHA384
        /// 0x00A8 = TLS_PSK_WITH_AES_128_GCM_SHA256
        public static let supportedCipherSuiteIDs: [UInt16] = [0x00AF, 0x00A8]
        public static let maximumReadByteCount = 1_048_576

        private let lock = NSLock()
        private let connection: NWConnection
        private let queue: DispatchQueue
        private var storedState: State = .idle
        private var connectCompletion: Completion?
        private var timeoutWorkItem: DispatchWorkItem?

        /// Creates a TLS-only connection to the negotiated listener port.
        /// The PSK must be the original 32-byte Pair-Verify shared secret.
        public init(
            host: NWEndpoint.Host,
            port: UInt16,
            pairVerifySharedSecret: Data,
            queue: DispatchQueue = .global(qos: .userInitiated)
        ) throws {
            guard port != 0, let endpointPort = NWEndpoint.Port(rawValue: port) else {
                throw TunnelError.invalidPort
            }
            guard pairVerifySharedSecret.count == 32 else {
                throw TunnelError.invalidPreSharedKey
            }

            let tls = NWProtocolTLS.Options()
            let options = tls.securityProtocolOptions
            sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
            sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)

            // Explicitly offer only the two cipher suites documented by the
            // protocol references. TLS negotiation selects the suite supported
            // by the device; there is no downgrade to plaintext.
            for suite in Self.supportedCipherSuiteIDs {
                sec_protocol_options_append_tls_ciphersuite(
                    options, tls_ciphersuite_t(rawValue: suite)!)
            }

            let psk = pairVerifySharedSecret.withUnsafeBytes { bytes in
                DispatchData(bytes: bytes)
            }
            let identity = DispatchData.empty
            sec_protocol_options_add_pre_shared_key(
                options, psk as __DispatchData, identity as __DispatchData)

            let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            connection = NWConnection(
                to: .hostPort(host: host, port: endpointPort), using: parameters)
            self.queue = queue
        }

        public var state: State {
            lock.lock()
            defer { lock.unlock() }
            return storedState
        }

        /// Completes only when the TLS 1.2 PSK handshake reaches NWConnection.ready.
        public func connect(timeout: TimeInterval = 12, completion: @escaping Completion) {
            guard timeout.isFinite, timeout > 0, timeout <= 30 else {
                completion(.failure(TunnelError.timedOut))
                return
            }

            lock.lock()
            guard storedState == .idle else {
                lock.unlock()
                completion(.failure(TunnelError.alreadyStarted))
                return
            }
            storedState = .connecting
            connectCompletion = completion
            let work = DispatchWorkItem { [weak self] in
                self?.fail(TunnelError.timedOut, cancelled: true)
            }
            timeoutWorkItem = work
            lock.unlock()

            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.completeConnect()
                case .failed(let error):
                    self.fail(error, cancelled: false)
                case .cancelled:
                    self.fail(TunnelError.closed, cancelled: true)
                default:
                    break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout, execute: work)
            connection.start(queue: queue)
        }

        /// Writes bytes into the authenticated TLS stream.
        public func send(_ data: Data, completion: @escaping Completion) {
            lock.lock()
            guard storedState == .ready else {
                lock.unlock()
                completion(.failure(TunnelError.notConnected))
                return
            }
            lock.unlock()

            connection.send(
                content: data,
                completion: .contentProcessed { error in
                    if let error {
                        completion(.failure(error))
                    } else {
                        completion(.success(()))
                    }
                })
        }

        /// Reads decrypted application bytes from the TLS stream.
        public func receive(
            maximumLength: Int = RemotePairingTLSPSKTunnel.maximumReadByteCount,
            completion: @escaping DataCompletion
        ) {
            guard (1...Self.maximumReadByteCount).contains(maximumLength) else {
                completion(.failure(TunnelError.invalidReadLength))
                return
            }
            lock.lock()
            guard storedState == .ready else {
                lock.unlock()
                completion(.failure(TunnelError.notConnected))
                return
            }
            lock.unlock()

            connection.receive(
                minimumIncompleteLength: 1,
                maximumLength: maximumLength
            ) { content, _, isComplete, error in
                if let error {
                    completion(.failure(error))
                } else if let content, !content.isEmpty {
                    completion(.success(content))
                } else if isComplete {
                    completion(.failure(TunnelError.emptyReceive))
                } else {
                    completion(.failure(TunnelError.emptyReceive))
                }
            }
        }

        public func cancel() {
            lock.lock()
            guard storedState != .cancelled else {
                lock.unlock()
                return
            }
            storedState = .cancelled
            let callback = connectCompletion
            connectCompletion = nil
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            lock.unlock()
            connection.cancel()
            callback?(.failure(TunnelError.closed))
        }

        private func completeConnect() {
            lock.lock()
            guard storedState == .connecting else {
                lock.unlock()
                return
            }
            storedState = .ready
            let callback = connectCompletion
            connectCompletion = nil
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            lock.unlock()
            callback?(.success(()))
        }

        private func fail(_ error: Error, cancelled: Bool) {
            lock.lock()
            guard storedState == .connecting else {
                lock.unlock()
                return
            }
            storedState = cancelled ? .cancelled : .failed(String(describing: error))
            let callback = connectCompletion
            connectCompletion = nil
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            lock.unlock()
            connection.cancel()
            callback?(.failure(error))
        }
    }
#endif
