//
//  RemotePairingSelfPairingHost.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(Network)
    @preconcurrency import Network

    /// Device-initiated, computer-free RemotePairing host.
    ///
    /// The host advertises the distinct pairable-host Bonjour service and
    /// accepts one bounded RPPairing session at a time. Pair-Setup itself is
    /// handled by RemotePairingPairSetupSession; this class owns only network
    /// framing, handshake negotiation, sequence checks and cancellation.
    public final class RemotePairingSelfPairingHost: @unchecked Sendable {
        public static let serviceType = "_remotepairing-pairable-host._tcp"
        public static let wireProtocolVersion = 26

        public enum HostError: Error, LocalizedError, Equatable, Sendable {
            case unsupportedOperatingSystem
            case alreadyStarted
            case listenerFailed
            case invalidAdvertisement
            case busy
            case invalidHandshake
            case invalidPairingEvent
            case timedOut
            case connectionClosed
            case tooManyInvalidCodes

            public var errorDescription: String? {
                switch self {
                case .unsupportedOperatingSystem:
                    return "Computer-free Settings pairing requires iOS 27 or later."
                case .alreadyStarted:
                    return "The pairable host is already running."
                case .listenerFailed:
                    return "The local Wi-Fi pairing listener could not start. Check Local Network permission and try again."
                case .invalidAdvertisement:
                    return "The pairable host identity could not produce a valid Bonjour authentication tag."
                case .busy:
                    return "Another device is already using the pairing listener."
                case .invalidHandshake:
                    return "The connecting device sent an unsupported RemotePairing handshake."
                case .invalidPairingEvent:
                    return "The connecting device sent an invalid Pair-Setup message."
                case .timedOut:
                    return "Pair-Setup timed out. Keep both devices awake and start pairing again."
                case .connectionClosed:
                    return "The Settings pairing connection closed before Pair-Setup completed."
                case .tooManyInvalidCodes:
                    return "Pair-Setup stopped after three incorrect codes. Start a new pairing attempt to generate a fresh code."
                }
            }
        }

        public typealias CodeHandler = @Sendable (String) -> Void
        public typealias CompletionHandler =
            @Sendable (Result<RemotePairingPairSetupSession.Result, Error>) -> Void
        public typealias StatusHandler = @Sendable (String) -> Void

        private let identity: RemotePairingPairSetupHostIdentity
        private let queue = DispatchQueue(label: "app.kagistore.remote-pairing.self-host")
        private let onCodeIssued: CodeHandler
        private let onCompleted: CompletionHandler
        private let onStatus: StatusHandler
        private let lock = NSLock()
        private var listener: NWListener?
        private var activeConnection: NWConnection?
        private var started = false
        private var invalidCodeAttempts = 0
        private var listenerRecoveryAttempts = 0
        private var listenerRecoveryWorkItem: DispatchWorkItem?
        private static let maximumInvalidCodeAttempts = 3
        private static let maximumListenerRecoveryAttempts = 3

        public init(
            identity: RemotePairingPairSetupHostIdentity,
            onCodeIssued: @escaping CodeHandler,
            onCompleted: @escaping CompletionHandler,
            onStatus: @escaping StatusHandler = { _ in }
        ) {
            self.identity = identity
            self.onCodeIssued = onCodeIssued
            self.onCompleted = onCompleted
            self.onStatus = onStatus
        }

        public func start() throws {
            #if os(iOS)
                guard #available(iOS 27.0, *) else {
                    throw HostError.unsupportedOperatingSystem
                }
            #else
                throw HostError.unsupportedOperatingSystem
            #endif

            lock.lock()
            guard !started else {
                lock.unlock()
                throw HostError.alreadyStarted
            }
            started = true
            invalidCodeAttempts = 0
            listenerRecoveryAttempts = 0
            lock.unlock()

            guard identity.pairableHostAuthTag != nil else {
                lock.lock()
                started = false
                lock.unlock()
                throw HostError.invalidAdvertisement
            }
            do {
                try createAndStartListener()
            } catch {
                lock.lock()
                started = false
                lock.unlock()
                throw error
            }
        }

        public func stop() {
            lock.lock()
            let listener = self.listener
            let connection = activeConnection
            self.listener = nil
            activeConnection = nil
            started = false
            listenerRecoveryWorkItem?.cancel()
            listenerRecoveryWorkItem = nil
            listenerRecoveryAttempts = 0
            lock.unlock()
            listener?.cancel()
            connection?.cancel()
            onStatus("Pairable host stopped; Bonjour advertisement withdrawn.")
        }

        private func accept(_ connection: NWConnection) {
            lock.lock()
            guard started, activeConnection == nil else {
                lock.unlock()
                connection.cancel()
                return
            }
            activeConnection = connection
            lock.unlock()

            let context = ConnectionContext(
                connection: connection,
                identity: identity,
                onCodeIssued: onCodeIssued,
                onCompleted: { [weak self] result in
                    self?.onCompleted(result)
                    self?.release(connection)
                },
                onRejected: { [weak self] error in
                    guard let self else { connection.cancel(); return }
                    if self.isStarted {
                        if let hostError = error as? HostError,
                            hostError == .tooManyInvalidCodes
                        {
                            self.onCompleted(.failure(hostError))
                        } else {
                            // A failed Settings connection is scoped to that
                            // attempt. Keep the pairable listener available so
                            // Settings can reconnect without relaunching KagiStore.
                            self.onStatus(error.localizedDescription)
                        }
                    }
                    self.release(connection)
                },
                onInvalidCodeAttempt: { [weak self] in
                    self?.registerInvalidCodeAttempt() ?? false
                })
            connection.stateUpdateHandler = { state in
                if case .failed = state {
                    context.fail(HostError.connectionClosed)
                } else if case .cancelled = state {
                    context.fail(HostError.connectionClosed)
                }
            }
            connection.start(queue: queue)
            context.receiveNext()
        }

        /// Counts invalid SRP proofs across every connection for this
        /// pairing run, so reconnecting cannot reset the three-attempt limit.
        private func registerInvalidCodeAttempt() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            invalidCodeAttempts += 1
            return invalidCodeAttempts < Self.maximumInvalidCodeAttempts
        }

        private func release(_ connection: NWConnection) {
            lock.lock()
            if activeConnection === connection { activeConnection = nil }
            lock.unlock()
            connection.cancel()
        }

        private var isStarted: Bool {
            lock.lock()
            defer { lock.unlock() }
            return started
        }

        /// Rebuilds the local-only Bonjour listener after a transient Wi-Fi
        /// or suspension failure. The host identity stays fixed for this
        /// in-flight Pair-Setup run; a new user-initiated run gets a fresh one.
        private func createAndStartListener() throws {
            guard let authTag = identity.pairableHostAuthTag else {
                throw HostError.invalidAdvertisement
            }
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .wifi
            parameters.acceptLocalOnly = true
            let listener = try NWListener(using: parameters, on: .any)
            listener.newConnectionLimit = 1
            listener.service = NWListener.Service(
                name: identity.identifier,
                type: RemotePairingSelfPairingHost.serviceType,
                domain: "local.",
                txtRecord: NWTXTRecord(dictionary: [
                    "name": identity.name,
                    "identifier": identity.identifier,
                    "authTag": authTag,
                    "model": identity.model,
                    "flags": "1",
                    "ver": "26",
                    "minVer": "17",
                ]))
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.serviceRegistrationUpdateHandler = { [weak self] change in
                self?.onStatus("Bonjour registration: \\(String(describing: change))")
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.onStatus("Pairable host is advertising over Wi-Fi.")
                case .waiting(let error):
                    self.onStatus("Waiting for a local Wi-Fi network: \\(error.localizedDescription)")
                case .failed(let error):
                    self.onStatus("Local Wi-Fi listener interrupted: \\(error.localizedDescription). Recovering…")
                    self.recoverListener(after: error)
                case .cancelled:
                    break
                default:
                    break
                }
            }
            lock.lock()
            guard started else {
                lock.unlock()
                listener.cancel()
                throw HostError.connectionClosed
            }
            self.listener = listener
            lock.unlock()
            listener.start(queue: queue)
        }

        private func recoverListener(after error: Error) {
            lock.lock()
            guard started else {
                lock.unlock()
                return
            }
            listenerRecoveryAttempts += 1
            let attempt = listenerRecoveryAttempts
            let oldListener = listener
            let oldConnection = activeConnection
            listener = nil
            activeConnection = nil
            lock.unlock()

            oldListener?.cancel()
            oldConnection?.cancel()

            guard attempt <= Self.maximumListenerRecoveryAttempts else {
                lock.lock()
                started = false
                listenerRecoveryWorkItem?.cancel()
                listenerRecoveryWorkItem = nil
                lock.unlock()
                onCompleted(.failure(HostError.listenerFailed))
                return
            }

            let delays: [TimeInterval] = [1, 2, 4]
            onStatus(
                "Reopening the Wi-Fi pairing listener (attempt \\(attempt)/\\(Self.maximumListenerRecoveryAttempts)): \\(error.localizedDescription)"
            )
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isStarted else { return }
                self.lock.lock()
                self.listenerRecoveryWorkItem = nil
                self.lock.unlock()
                do {
                    try self.createAndStartListener()
                } catch {
                    self.recoverListener(after: error)
                }
            }
            lock.lock()
            listenerRecoveryWorkItem?.cancel()
            listenerRecoveryWorkItem = work
            lock.unlock()
            queue.asyncAfter(
                deadline: .now() + delays[attempt - 1],
                execute: work)
        }
    }

    private final class ConnectionContext: @unchecked Sendable {
        private let connection: NWConnection
        private let identity: RemotePairingPairSetupHostIdentity
        private let onCodeIssued: RemotePairingSelfPairingHost.CodeHandler
        private let onCompleted: RemotePairingSelfPairingHost.CompletionHandler
        private let onRejected: @Sendable (Error) -> Void
        private let onInvalidCodeAttempt: @Sendable () -> Bool
        private var decoder = RemotePairingFrameDecoder()
        private var sequenceMonitor = RemotePairingSequenceMonitor(peer: .host)
        private var outgoingSequence: UInt32 = 0
        private var pairingSession: RemotePairingPairSetupSession?
        private var didFinish = false
        private var timeoutWorkItem: DispatchWorkItem?
        private let lock = NSLock()

        init(
            connection: NWConnection,
            identity: RemotePairingPairSetupHostIdentity,
            onCodeIssued: @escaping RemotePairingSelfPairingHost.CodeHandler,
            onCompleted: @escaping RemotePairingSelfPairingHost.CompletionHandler,
            onRejected: @escaping @Sendable (Error) -> Void,
            onInvalidCodeAttempt: @escaping @Sendable () -> Bool
        ) {
            self.connection = connection
            self.identity = identity
            self.onCodeIssued = onCodeIssued
            self.onCompleted = onCompleted
            self.onRejected = onRejected
            self.onInvalidCodeAttempt = onInvalidCodeAttempt
        }

        func receiveNext() {
            lock.lock()
            if timeoutWorkItem == nil {
                let timeout = DispatchWorkItem { [weak self] in
                    self?.fail(RemotePairingSelfPairingHost.HostError.timedOut)
                }
                timeoutWorkItem = timeout
                DispatchQueue.global(qos: .userInitiated).asyncAfter(
                    deadline: .now() + 120,
                    execute: timeout)
            }
            let finished = didFinish
            lock.unlock()
            guard !finished else { return }
            connection.receive(
                minimumIncompleteLength: 1,
                maximumLength: RemotePairingEnvelope.maximumBodyByteCount
                    + RemotePairingEnvelope.headerByteCount
            ) { [weak self] data, _, isComplete, error in
                guard let self, !self.isFinished else { return }
                if let error {
                    self.fail(error)
                    return
                }
                if let data, !data.isEmpty {
                    self.decoder.append(data)
                    do {
                        while let envelope = try self.decoder.next() {
                            try self.handle(envelope)
                            if self.isFinished { return }
                        }
                    } catch {
                        self.fail(error)
                        return
                    }
                }
                if isComplete {
                    self.fail(RemotePairingSelfPairingHost.HostError.connectionClosed)
                } else {
                    self.receiveNext()
                }
            }
        }

        private var isFinished: Bool {
            lock.lock()
            defer { lock.unlock() }
            return didFinish
        }

        private func handle(_ envelope: RemotePairingEnvelope) throws {
            try sequenceMonitor.accept(envelope)
            // The connecting Settings device sends frames with origin "host";
            // this app is the accessory/device role and answers as "device".
            // The sequence monitor is configured for that same remote host role.
            guard envelope.origin == .host else {
                throw RemotePairingSelfPairingHost.HostError.invalidHandshake
            }
            if let handshake = envelope.handshake {
                guard handshake.attemptPairVerify != true,
                    handshake.wireProtocolVersion != nil
                else { throw RemotePairingSelfPairingHost.HostError.invalidHandshake }
                try sendHandshakeResponse()
                return
            }
            guard let pairingData = envelope.pairingData,
                pairingData.kind == "setupManualPairing"
            else { throw RemotePairingSelfPairingHost.HostError.invalidPairingEvent }

            if pairingSession == nil {
                let initialItems = try TLV8.decode(Array(pairingData.bytes))
                guard TLV8.value(of: 0x00, in: initialItems) == [0x00],
                    TLV8.value(of: 0x06, in: initialItems) == [0x01]
                else { throw RemotePairingSelfPairingHost.HostError.invalidPairingEvent }
                var generator = SystemRandomNumberGenerator()
                let code = String(format: "%06d", Int.random(in: 0...999_999, using: &generator))
                pairingSession = try RemotePairingPairSetupSession(
                    setupCode: code,
                    hostIdentity: identity)
                onCodeIssued(code)
            }
            guard let pairingSession else {
                throw RemotePairingSelfPairingHost.HostError.invalidPairingEvent
            }
            let response: Data
            do {
                response = try pairingSession.receive(pairingData.bytes)
            } catch RemotePairingPairSetupSession.SessionError.invalidClientProof {
                // A wrong six-digit code invalidates only this Pair-Setup
                // exchange. Keep the listener/connection available so the
                // device can start a fresh M1 exchange with a new code.
                pairingSession = nil
                onCodeIssued("")
                let rejection = Data(
                    TLV8.encode([
                        TLV8.Item(type: 0x06, value: [0x04]),
                        TLV8.Item(type: 0x07, value: [0x02]),
                    ]))
                let mayRetry = onInvalidCodeAttempt()
                if mayRetry {
                    try sendPairingData(rejection)
                } else {
                    try sendPairingData(rejection) { [weak self] in
                        self?.finish(
                            .failure(
                                RemotePairingSelfPairingHost.HostError.tooManyInvalidCodes))
                    }
                }
                return
            }
            if pairingSession.state == .completed, let result = pairingSession.result {
                try sendPairingData(response) { [weak self] in self?.finish(.success(result)) }
            } else {
                try sendPairingData(response)
            }
        }

        private func sendHandshakeResponse() throws {
            let handshake: RemotePairingJSON = .object([
                "wireProtocolVersion": .number(Double(RemotePairingSelfPairingHost.wireProtocolVersion)),
                "minimumSupportedWireProtocolVersion": .number(8),
                "deviceOptions": .object([
                    "allowsPairSetup": .bool(true),
                    "allowsPinlessPairing": .bool(false),
                    "allowsIncomingTunnelConnections": .bool(false),
                    "allowsUpgradeOfLockdownPairings": .bool(false),
                    "allowsSharingSensitiveInfo": .bool(false),
                ]),
                "peerDeviceInfo": .object([
                    "udid": .string(""),
                    "deviceKVSIncludesSensitiveInfo": .bool(false),
                    "identifier": .string(identity.identifier),
                    "name": .string(identity.name),
                    "model": .string(identity.model),
                ]),
            ])
            let response: RemotePairingJSON = .object([
                "response": .object([
                    "forRequestIdentifier": .number(0),
                    "_1": .object([
                        "handshake": .object(["_0": handshake])
                    ]),
                ])
            ])
            try send(value: response)
        }

        private func sendPairingData(
            _ data: Data,
            completion: @escaping @Sendable () -> Void = {}
        ) throws {
            let event: RemotePairingJSON = .object([
                "event": .object([
                    "_0": .object([
                        "pairingData": .object([
                            "_0": .object([
                                "data": .string(data.base64EncodedString()),
                                "kind": .string("setupManualPairing"),
                                "startNewSession": .bool(false),
                            ])
                        ])
                    ])
                ])
            ])
            try send(value: event, completion: completion)
        }

        private func send(
            value: RemotePairingJSON,
            completion: @escaping @Sendable () -> Void = {}
        ) throws {
            let root: RemotePairingJSON = .object([
                "message": .object(["plain": .object(["_0": value])]),
                "originatedBy": .string(RemotePairingEnvelope.Origin.device.rawValue),
                "sequenceNumber": .number(Double(outgoingSequence)),
            ])
            let envelope = try RemotePairingEnvelope(
                root: root,
                originatedBy: RemotePairingEnvelope.Origin.device.rawValue,
                sequenceNumber: outgoingSequence)
            outgoingSequence &+= 1
            connection.send(
                content: envelope.frame(),
                completion: .contentProcessed { [weak self] error in
                    if let error {
                        self?.fail(error)
                    } else {
                        completion()
                    }
                })
        }

        func fail(_ error: Error) {
            finish(.failure(error))
        }

        private func finish(
            _ result: Result<RemotePairingPairSetupSession.Result, Error>
        ) {
            lock.lock()
            guard !didFinish else {
                lock.unlock()
                return
            }
            didFinish = true
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            lock.unlock()
            switch result {
            case .success:
                onCompleted(result)
            case .failure(let error):
                onRejected(error)
            }
        }
    }
#endif
