// Copyright (c) KagiStore. All rights reserved.

import Foundation
@preconcurrency import Network

/// UDP loopback endpoint that reflects authenticated IPv4 packets for 10.7.0.1.
public actor LoopbackTunnelServer {
    public enum Status: Sendable, Equatable {
        case stopped
        case starting
        case listening
        case portInUse(String)
        case failed(String)

        public var message: String {
            switch self {
            case .stopped: "Loopback responder stopped."
            case .starting: "Starting loopback responder…"
            case .listening: "Listening on 127.0.0.1:51820."
            case .portInUse(let reason): "UDP port 51820 is already in use. Free the port and retry. \(reason)"
            case .failed(let reason): "The loopback responder could not start: \(reason)"
            }
        }
    }

    public static let host = "127.0.0.1"
    public static let port: UInt16 = 51_820

    private let identityStore: LoopbackTunnelIdentityStore
    private let queue = DispatchQueue(label: "local.loopback-tunnel")
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var noise: LoopbackNoiseEngine?
    private var startContinuation: CheckedContinuation<Void, any Error>?
    private(set) var currentStatus: Status = .stopped

    public init(identityStore: LoopbackTunnelIdentityStore = LoopbackTunnelIdentityStore()) {
        self.identityStore = identityStore
    }

    public func status() -> Status { currentStatus }

    public func profile() async throws -> LoopbackTunnelIdentity {
        try await identityStore.loadOrCreate()
    }

    public func start() async throws {
        if case .listening = currentStatus { return }
        if currentStatus == .starting { return }
        if listener != nil { stop() }
        currentStatus = .starting
        do {
            let identity = try await identityStore.loadOrCreate()
            noise = try LoopbackNoiseEngine(identity: identity)
            let parameters = NWParameters.udp
            parameters.requiredLocalEndpoint = .hostPort(
                host: NWEndpoint.Host(Self.host),
                port: NWEndpoint.Port(rawValue: Self.port)!
            )
            let createdListener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: Self.port)!)
            listener = createdListener
            createdListener.newConnectionHandler = { [weak self] connection in
                Task { await self?.serve(connection) }
            }
            createdListener.stateUpdateHandler = { [weak self] state in
                Task { await self?.listenerChanged(state, listener: createdListener) }
            }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                startContinuation = continuation
                createdListener.start(queue: queue)
            }
        } catch {
            if listener != nil { stop() }
            if error is CancellationError {
                currentStatus = .stopped
                throw error
            }
            if case .portInUse = currentStatus { throw error }
            let message = error.localizedDescription
            currentStatus = Self.isAddressInUse(error) ? .portInUse(message) : .failed(message)
            throw error
        }
    }

    public func stop() {
        startContinuation?.resume(throwing: CancellationError())
        startContinuation = nil
        listener?.cancel()
        listener = nil
        for connection in connections { connection.cancel() }
        connections.removeAll()
        noise = nil
        currentStatus = .stopped
    }

    private func listenerChanged(_ state: NWListener.State, listener expectedListener: NWListener) {
        guard listener === expectedListener else { return }
        switch state {
        case .ready:
            currentStatus = .listening
            startContinuation?.resume()
            startContinuation = nil
        case .failed(let error):
            currentStatus = Self.isAddressInUse(error)
                ? .portInUse(error.localizedDescription)
                : .failed(error.localizedDescription)
            startContinuation?.resume(throwing: error)
            startContinuation = nil
            expectedListener.cancel()
            listener = nil
        case .cancelled:
            if case .portInUse = currentStatus { return }
            if currentStatus != .stopped { currentStatus = .stopped }
        default:
            break
        }
    }

    private func serve(_ connection: NWConnection) async {
        connections.append(connection)
        connection.start(queue: queue)
        defer {
            connection.cancel()
            connections.removeAll { $0 === connection }
        }
        do {
            while listener != nil {
                guard let datagram = try await receiveMessage(from: connection), !datagram.isEmpty else { continue }
                guard var noise else { continue }
                let response = noise.handle(datagram)
                self.noise = noise
                if let response { try await send(response, over: connection) }
            }
        } catch {
            // A peer closing its UDP flow is normal; listener status carries bind errors.
        }
    }

    private func receiveMessage(from connection: NWConnection) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receiveMessage { content, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if isComplete, content == nil {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: content ?? Data())
                }
            }
        }
    }

    private func send(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    private static func isAddressInUse(_ error: any Error) -> Bool {
        guard let networkError = error as? NWError,
              case .posix(let code) = networkError else { return false }
        return code == .EADDRINUSE
    }
}
