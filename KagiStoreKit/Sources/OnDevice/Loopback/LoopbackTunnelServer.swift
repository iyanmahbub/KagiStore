//
//  LoopbackTunnelServer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
@preconcurrency import Network

/// The UDP endpoint that answers the loopback peer.
///
/// One socket on `127.0.0.1:51820`, no forwarding and no outbound connections:
/// every reply is either a handshake response or a reflected packet the peer
/// itself sent to this device. A bind conflict is a first-class state rather
/// than a thrown string, because the usual cause is another tunnel already
/// holding the port and the remedy is the user's, not the code's.
public actor LoopbackTunnelServer {
    /// What the responder is doing right now.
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
            case .listening: "Listening on \(LoopbackTunnelServer.host):\(LoopbackTunnelServer.port)."
            case .portInUse(let reason):
                "UDP port \(LoopbackTunnelServer.port) is already in use. Free the port and retry. \(reason)"
            case .failed(let reason): "The loopback responder could not start: \(reason)"
            }
        }

        public var isRunning: Bool {
            if case .listening = self { return true }
            return false
        }
    }

    public static let host = LoopbackProxy.loopbackAddress
    public static let port: UInt16 = LoopbackProxy.defaultPort

    private let identityStore: LoopbackTunnelIdentityStore
    private let queue = DispatchQueue(label: "local.kagistore.loopback-tunnel")
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var noise: LoopbackNoiseEngine?
    private var startContinuation: CheckedContinuation<Void, any Error>?
    private(set) var currentStatus: Status = .stopped

    public init(identityStore: LoopbackTunnelIdentityStore = LoopbackTunnelIdentityStore()) {
        self.identityStore = identityStore
    }

    public func status() -> Status { currentStatus }

    /// The identity behind the running responder, creating it on first use.
    public func identity() async throws -> LoopbackTunnelIdentity {
        try await identityStore.loadOrCreate()
    }

    public func start() async throws {
        if currentStatus.isRunning || currentStatus == .starting { return }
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
            let createdListener = try NWListener(
                using: parameters, on: NWEndpoint.Port(rawValue: Self.port)!)
            listener = createdListener
            createdListener.newConnectionHandler = Self.newConnectionHandler(self)
            createdListener.stateUpdateHandler = Self.listenerStateHandler(
                self, listener: createdListener)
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

    private nonisolated static func newConnectionHandler(
        _ server: LoopbackTunnelServer
    ) -> @Sendable (NWConnection) -> Void {
        { [weak server] connection in
            Task { await server?.serve(connection) }
        }
    }

    private nonisolated static func listenerStateHandler(
        _ server: LoopbackTunnelServer,
        listener: NWListener
    ) -> @Sendable (NWListener.State) -> Void {
        { [weak server] state in
            Task { await server?.listenerChanged(state, listener: listener) }
        }
    }

    private func listenerChanged(_ state: NWListener.State, listener expectedListener: NWListener) {
        guard listener === expectedListener else { return }
        switch state {
        case .ready:
            currentStatus = .listening
            startContinuation?.resume()
            startContinuation = nil
        case .failed(let error):
            currentStatus =
                Self.isAddressInUse(error)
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
                guard let datagram = try await receiveMessage(from: connection), !datagram.isEmpty
                else { continue }
                guard var noise else { continue }
                let response = noise.handle(datagram)
                self.noise = noise
                if let response { try await send(response, over: connection) }
            }
        } catch {
            // A peer closing its UDP flow is normal; the listener status carries bind errors.
        }
    }

    private func receiveMessage(from connection: NWConnection) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            LoopbackTunnelNetworkCallbacks.receiveMessage(from: connection, continuation: continuation)
        }
    }

    private func send(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            LoopbackTunnelNetworkCallbacks.send(data, over: connection, continuation: continuation)
        }
    }

    private static func isAddressInUse(_ error: any Error) -> Bool {
        guard let networkError = error as? NWError,
            case .posix(let code) = networkError
        else { return false }
        return code == .EADDRINUSE
    }
}

private enum LoopbackTunnelNetworkCallbacks {
    nonisolated static func receiveMessage(
        from connection: NWConnection,
        continuation: CheckedContinuation<Data?, any Error>
    ) {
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

    nonisolated static func send(
        _ data: Data,
        over connection: NWConnection,
        continuation: CheckedContinuation<Void, any Error>
    ) {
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
}
