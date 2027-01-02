//
//  RemotePairingTCPControlChannel.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network)
    @preconcurrency import Network

    /// A bounded TCP carrier for the RemotePairing control protocol.
    ///
    /// A successful TCP connection and a valid handshake are not Pair-Verify.
    /// Callers must complete cryptographic verification before granting trust or
    /// installation capabilities.
    public final class RemotePairingTCPControlChannel: @unchecked Sendable {
        public enum State: Equatable, Sendable {
            case idle
            case connecting
            case ready
            case failed(String)
            case cancelled
        }

        public enum ChannelError: Error, Equatable, Sendable {
            case alreadyStarted
            case notConnected
            case timedOut
            case closed
            case emptyReceive
            case encryptionNotConfigured
            case plaintextDisabledAfterVerification
            case pairVerifyNotComplete
        }

        public typealias Completion = @Sendable (Result<Void, Error>) -> Void
        public typealias EnvelopeCompletion = @Sendable (Result<RemotePairingEnvelope, Error>) -> Void

        private let lock = NSLock()
        private let connection: NWConnection
        private let queue: DispatchQueue
        private var storedState: State = .idle
        private var connectCompletion: Completion?
        private var timeoutWorkItem: DispatchWorkItem?
        private var decoder = RemotePairingFrameDecoder()
        private var receiveMonitor = RemotePairingSequenceMonitor(peer: .device)
        private var sendSequence: UInt32 = 0
        private var receiveInProgress = false
        private var encryptedStream: RemotePairingEncryptedControlStream?
        private weak var encryptedPairVerifySession: RemotePairingPairVerifySession?

        public init(endpoint: NWEndpoint, queue: DispatchQueue = .global(qos: .userInitiated)) {
            connection = NWConnection(to: endpoint, using: .tcp)
            self.queue = queue
        }

        public var state: State {
            lock.lock()
            defer { lock.unlock() }
            return storedState
        }

        /// The resolved remote host after the service endpoint has connected.
        /// Used for the separately negotiated tunnel listener, never as identity proof.
        public var connectedRemoteHost: NWEndpoint.Host? {
            guard case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint else {
                return nil
            }
            return host
        }

        /// Opens the TCP stream. This does not authenticate the remote device.
        public func connect(timeout: TimeInterval = 10, completion: @escaping Completion) {
            lock.lock()
            guard storedState == .idle else {
                lock.unlock()
                completion(.failure(ChannelError.alreadyStarted))
                return
            }
            storedState = .connecting
            connectCompletion = completion
            let boundedTimeout = min(max(timeout, 1), 30)
            let work = DispatchWorkItem { [weak self] in
                self?.failConnect(ChannelError.timedOut)
            }
            timeoutWorkItem = work
            lock.unlock()

            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.completeConnect()
                case .failed(let error):
                    self.failConnect(error)
                case .cancelled:
                    self.failConnect(ChannelError.closed)
                default:
                    break
                }
            }
            queue.asyncAfter(deadline: .now() + boundedTimeout, execute: work)
            connection.start(queue: queue)
        }

        /// Sends the protocol handshake request as the first host frame.
        /// A successful write is not evidence that the peer authenticated.
        public func sendHandshake(
            attemptPairVerify: Bool = false,
            completion: @escaping Completion
        ) {
            lock.lock()
            guard storedState == .ready else {
                lock.unlock()
                completion(.failure(ChannelError.notConnected))
                return
            }
            let sequence = sendSequence
            sendSequence &+= 1
            lock.unlock()

            do {
                let envelope = try RemotePairingHandshakeRequest.envelope(
                    attemptPairVerify: attemptPairVerify, sequenceNumber: sequence)
                connection.send(
                    content: envelope.frame(),
                    completion: .contentProcessed { error in
                        if let error {
                            completion(.failure(error))
                        } else {
                            completion(.success(()))
                        }
                    })
            } catch {
                completion(.failure(error))
            }
        }

        /// Sends a host-originated payload with a channel-managed sequence number.
        public func send(root payload: RemotePairingJSON, completion: @escaping Completion) {
            lock.lock()
            guard storedState == .ready else {
                lock.unlock()
                completion(.failure(ChannelError.notConnected))
                return
            }
            guard encryptedStream == nil else {
                lock.unlock()
                completion(.failure(ChannelError.plaintextDisabledAfterVerification))
                return
            }
            let sequence = sendSequence
            sendSequence &+= 1
            lock.unlock()

            do {
                let root = RemotePairingJSON.object([
                    "originatedBy": .string(RemotePairingEnvelope.Origin.host.rawValue),
                    "sequenceNumber": .number(Double(sequence)),
                    "request": payload,
                ])
                let envelope = try RemotePairingEnvelope(
                    root: root, originatedBy: RemotePairingEnvelope.Origin.host.rawValue,
                    sequenceNumber: sequence)
                connection.send(
                    content: envelope.frame(),
                    completion: .contentProcessed { error in
                        if let error {
                            completion(.failure(error))
                        } else {
                            completion(.success(()))
                        }
                    })
            } catch {
                completion(.failure(error))
            }
        }

        /// Sends a PairingData event on the event channel (not as a request).
        public func sendPairingData(
            _ data: Data,
            kind: String = "verifyManualPairing",
            startNewSession: Bool,
            completion: @escaping Completion
        ) {
            lock.lock()
            guard storedState == .ready else {
                lock.unlock()
                completion(.failure(ChannelError.notConnected))
                return
            }
            guard encryptedStream == nil else {
                lock.unlock()
                completion(.failure(ChannelError.plaintextDisabledAfterVerification))
                return
            }
            let sequence = sendSequence
            sendSequence &+= 1
            lock.unlock()

            do {
                let envelope = try RemotePairingPairingDataEvent.envelope(
                    data: data, kind: kind, startNewSession: startNewSession,
                    sequenceNumber: sequence)
                connection.send(
                    content: envelope.frame(),
                    completion: .contentProcessed { error in
                        if let error {
                            completion(.failure(error))
                        } else {
                            completion(.success(()))
                        }
                    })
            } catch {
                completion(.failure(error))
            }
        }

        /// Installs the post-verify codec. The caller must provide the secret only
        /// after RemotePairingPairVerifySession reaches state 4.
        public func enableEncryptedStream(
            after pairVerifySession: RemotePairingPairVerifySession
        ) throws {
            guard pairVerifySession.state == .verified,
                let sharedSecret = pairVerifySession.authenticatedSharedSecret
            else { throw ChannelError.pairVerifyNotComplete }

            lock.lock()
            if encryptedStream != nil {
                let sameSession = encryptedPairVerifySession === pairVerifySession
                lock.unlock()
                guard sameSession else { throw ChannelError.plaintextDisabledAfterVerification }
                return
            }
            guard storedState == .ready else {
                lock.unlock()
                throw ChannelError.notConnected
            }
            lock.unlock()

            let codec = try RemotePairingEncryptedControlStream(
                authenticatedSharedSecret: sharedSecret)
            lock.lock()
            defer { lock.unlock() }
            guard storedState == .ready, encryptedStream == nil else {
                codec.close()
                throw ChannelError.plaintextDisabledAfterVerification
            }
            encryptedStream = codec
            encryptedPairVerifySession = pairVerifySession
        }

        /// Sends one JSON object using message.streamEncrypted._0 (base64).
        /// Only one encrypted request may be outstanding; the matching response
        /// must be decrypted before the next request can be sealed.
        public func sendEncryptedRequest(
            jsonPayload: Data,
            completion: @escaping Completion
        ) {
            let parsed: Any
            do {
                parsed = try JSONSerialization.jsonObject(with: jsonPayload, options: [])
            } catch {
                completion(.failure(RemotePairingWireError.malformedJSON("encrypted request is not JSON")))
                return
            }
            guard parsed is [String: Any] else {
                completion(.failure(RemotePairingWireError.malformedJSON("encrypted request must be a JSON object")))
                return
            }

            lock.lock()
            guard storedState == .ready, let codec = encryptedStream else {
                lock.unlock()
                completion(.failure(ChannelError.encryptionNotConfigured))
                return
            }
            lock.unlock()

            do {
                let ciphertext = try codec.seal(jsonPayload)
                lock.lock()
                let outerSequence = sendSequence
                sendSequence &+= 1
                lock.unlock()
                let envelope = try RemotePairingEncryptedMessage.envelope(
                    ciphertext: ciphertext, origin: .host, sequenceNumber: outerSequence)
                connection.send(
                    content: envelope.frame(),
                    completion: .contentProcessed { [weak self] error in
                        if let error {
                            codec.close()
                            self?.cancel()
                            completion(.failure(error))
                        } else {
                            completion(.success(()))
                        }
                    })
            } catch {
                if let streamError = error as? RemotePairingEncryptedControlStream.StreamError,
                    streamError == .requestInProgress
                {
                    completion(.failure(streamError))
                    return
                }
                codec.close()
                completion(.failure(error))
                cancel()
            }
        }

        /// Authenticates and decrypts a received encrypted response. receiveNext()
        /// must be used first so the outer device-origin/sequence monitor also runs.
        public func decryptEncryptedResponse(_ envelope: RemotePairingEnvelope) throws -> Data {
            lock.lock()
            let codec = encryptedStream
            lock.unlock()
            guard let codec else { throw ChannelError.encryptionNotConfigured }
            guard envelope.originatedBy == RemotePairingEnvelope.Origin.device.rawValue else {
                codec.close()
                throw RemotePairingWireError.unexpectedOrigin(
                    expected: RemotePairingEnvelope.Origin.device.rawValue,
                    actual: envelope.originatedBy)
            }
            do {
                return try codec.open(RemotePairingEncryptedMessage.ciphertext(from: envelope))
            } catch {
                codec.close()
                throw error
            }
        }

        /// Receives one complete device frame and validates origin and sequence.
        /// Only one outstanding receive is allowed; partial frames are accumulated
        /// by the bounded frame decoder.
        public func receiveNext(completion: @escaping EnvelopeCompletion) {
            lock.lock()
            guard storedState == .ready else {
                lock.unlock()
                completion(.failure(ChannelError.notConnected))
                return
            }
            guard !receiveInProgress else {
                lock.unlock()
                completion(.failure(ChannelError.alreadyStarted))
                return
            }
            receiveInProgress = true
            lock.unlock()

            // A previous TCP read may have contained more than one complete frame.
            // Drain the decoder before asking Network.framework for more bytes;
            // otherwise a coalesced frame can remain stranded indefinitely.
            if !drainBufferedFrame(completion: completion) {
                receiveChunk(completion: completion)
            }
        }

        public func cancel() {
            lock.lock()
            storedState = .cancelled
            let pending = connectCompletion
            connectCompletion = nil
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            receiveInProgress = false
            encryptedStream?.close()
            encryptedStream = nil
            encryptedPairVerifySession = nil
            lock.unlock()
            connection.cancel()
            pending?(.failure(ChannelError.closed))
        }

        private func completeConnect() {
            lock.lock()
            guard storedState == .connecting else {
                lock.unlock()
                return
            }
            storedState = .ready
            let completion = connectCompletion
            connectCompletion = nil
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            lock.unlock()
            completion?(.success(()))
        }

        private func failConnect(_ error: Error) {
            lock.lock()
            guard storedState == .connecting else {
                lock.unlock()
                return
            }
            storedState = .failed(String(describing: error))
            let completion = connectCompletion
            connectCompletion = nil
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            lock.unlock()
            connection.cancel()
            completion?(.failure(error))
        }

        /// Delivers a frame already buffered by an earlier TCP read, if present.
        /// The decoder and sequence monitor are protected by the same lock so a
        /// concurrent receive cannot consume or validate the same frame twice.
        private func drainBufferedFrame(completion: @escaping EnvelopeCompletion) -> Bool {
            lock.lock()
            let decoded: Result<RemotePairingEnvelope?, Error>
            do {
                decoded = .success(try decoder.next())
            } catch {
                decoded = .failure(error)
            }

            switch decoded {
            case .success(.none):
                lock.unlock()
                return false
            case .failure(let error):
                receiveInProgress = false
                lock.unlock()
                completion(.failure(error))
                cancel()
                return true
            case .success(.some(let envelope)):
                do {
                    try receiveMonitor.accept(envelope)
                    receiveInProgress = false
                    lock.unlock()
                    completion(.success(envelope))
                } catch {
                    receiveInProgress = false
                    lock.unlock()
                    completion(.failure(error))
                    cancel()
                }
                return true
            }
        }

        private func receiveChunk(completion: @escaping EnvelopeCompletion) {
            connection.receive(
                minimumIncompleteLength: 1,
                maximumLength: RemotePairingEnvelope.headerByteCount
                    + RemotePairingEnvelope.maximumBodyByteCount
            ) { [weak self] content, _, isComplete, error in
                guard let self else { return }
                if let error {
                    self.finishReceive(.failure(error), completion: completion)
                    return
                }
                if let content, !content.isEmpty {
                    self.lock.lock()
                    self.decoder.append(content)
                    let decoded: Result<RemotePairingEnvelope?, Error>
                    do {
                        decoded = .success(try self.decoder.next())
                    } catch {
                        decoded = .failure(error)
                    }
                    self.lock.unlock()

                    switch decoded {
                    case .failure(let error):
                        self.finishReceive(.failure(error), completion: completion)
                        self.cancel()
                    case .success(.some(let envelope)):
                        self.lock.lock()
                        let validation: Result<Void, Error>
                        do {
                            try self.receiveMonitor.accept(envelope)
                            validation = .success(())
                        } catch {
                            validation = .failure(error)
                        }
                        self.lock.unlock()
                        switch validation {
                        case .success:
                            self.finishReceive(.success(envelope), completion: completion)
                        case .failure(let error):
                            self.finishReceive(.failure(error), completion: completion)
                            self.cancel()
                        }
                    case .success(.none):
                        if isComplete {
                            self.finishReceive(.failure(ChannelError.emptyReceive), completion: completion)
                        } else {
                            self.receiveChunk(completion: completion)
                        }
                    }
                } else if isComplete {
                    self.finishReceive(.failure(ChannelError.emptyReceive), completion: completion)
                } else {
                    self.receiveChunk(completion: completion)
                }
            }
        }

        private func finishReceive(
            _ result: Result<RemotePairingEnvelope, Error>,
            completion: @escaping EnvelopeCompletion
        ) {
            lock.lock()
            receiveInProgress = false
            lock.unlock()
            completion(result)
        }
    }
#endif
