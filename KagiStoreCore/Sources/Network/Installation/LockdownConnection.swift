// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Network

/// Serializes the ready, failure, and timeout callbacks so they resume once.
/// Access to `hasResumed` is guarded by `lock`.
private final class LockdownContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var hasResumed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !hasResumed else { return false }
        hasResumed = true
        return true
    }
}

/// Framing codec for classic Lockdown property-list messages.
///
/// Control messages use a 4-byte big-endian length prefix and a binary property list. Classic
/// Lockdown services may separately upgrade their service socket to TLS; RPPairing/CDTunnel is not supported.
public enum LockdownCodec {
    /// Reads Lockdown's optional service TLS-upgrade flag without relying on plist scalar bridging.
    public static func serviceRequiresSSL(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        return value as? Bool ?? false
    }

    /// Encodes a property list message with the 4-byte big-endian length prefix the device expects.
    public static func frame(_ message: [String: Any]) throws -> Data {
        let body = try PropertyListSerialization.data(fromPropertyList: message, format: .binary, options: 0)
        var length = UInt32(body.count).bigEndian
        var framed = Data(bytes: &length, count: 4)
        framed.append(body)
        return framed
    }

    /// Splits a length-prefixed stream into complete property-list messages.
    public struct MessageReader {
        private var buffer = Data()

        public init() {}

        public mutating func append(_ chunk: Data) {
            buffer.append(chunk)
        }

        /// Returns the next complete message, or `nil` when more bytes are needed.
        public mutating func next() throws -> [String: Any]? {
            guard buffer.count >= 4 else { return nil }
            // Copy the header first: `Data.prefix(_:)` returns a non-contiguous slice.
            let header = [UInt8](buffer.prefix(4))
            let length = UInt32(header[0]) << 24
                | UInt32(header[1]) << 16
                | UInt32(header[2]) << 8
                | UInt32(header[3])
            let total = 4 + Int(length)
            guard buffer.count >= total else { return nil }
            // Slice-relative indexes: copy the whole buffer out by offset, then drop the bytes.
            let body = Data([UInt8](buffer)[4..<total])
            buffer.removeSubrange(0..<total)
            let plist = try PropertyListSerialization.propertyList(from: body, options: [], format: nil)
            guard let dictionary = plist as? [String: Any] else {
                throw LockdownError.malformedMessage
            }
            return dictionary
        }
    }

    public enum LockdownError: LocalizedError, Equatable {
        case malformedMessage
        case notPaired
        case unsupportedPairingFormat
        case serviceUnavailable(String)
        case deviceError(String)
        case connectionClosed

        public var errorDescription: String? {
            switch self {
            case .malformedMessage: "The device sent a malformed Lockdown message."
            case .notPaired: "The pairing record is not trusted by this device. Re-pair and import a fresh file."
            case .unsupportedPairingFormat:
                "Classic Lockdown pairing is supported; iOS 17.4+ RPPairing/CDTunnel is not yet supported (planned)."
            case .serviceUnavailable(let name): "The device did not expose the \(name) service."
            case .deviceError(let reason): reason
            case .connectionClosed: "The device closed the tunnel."
            }
        }
    }
}

/// A decoded Lockdown property-list response that can cross the connection actor boundary.
///
/// The backing plist uses immutable containers and is never mutated after decoding.
public struct LockdownMessage: @unchecked Sendable {
    private let values: [String: Any]

    fileprivate init(_ values: [String: Any]) {
        self.values = values
    }

    public subscript(_ key: String) -> Any? {
        values[key]
    }
}

/// A classic Lockdown plist conversation over one raw TCP connection; this is not RPPairing or TLS-PSK.
public actor LockdownConnection {
    private let connection: NWConnection
    private let tlsIdentity: LockdownTLSIdentity?
    private var reader = LockdownCodec.MessageReader()
    private var rawBuffer = Data()

    public init(host: String, port: UInt16 = 62_078) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 62_078,
            using: NWParameters(tls: nil, tcp: tcp)
        )
        tlsIdentity = nil
    }

    public init(host: String, port: UInt16, tlsCredentials: LockdownTLSCredentials) throws {
        let identity = try LockdownTLSIdentity(credentials: tlsCredentials)
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 62_078,
            using: identity.parameters()
        )
        tlsIdentity = identity
    }

    public func start(timeout: TimeInterval = 10) async throws {
        let queue = DispatchQueue(label: "com.kagistore.lockdown")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let resumeGate = LockdownContinuationGate()
            let resumeOnce: @Sendable (Result<Void, any Error>) -> Void = { result in
                guard resumeGate.claim() else { return }
                continuation.resume(with: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    resumeOnce(.success(()))
                case .failed(let error):
                    resumeOnce(.failure(error))
                case .cancelled:
                    resumeOnce(.failure(LockdownCodec.LockdownError.connectionClosed))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                resumeOnce(.failure(LockdownCodec.LockdownError.connectionClosed))
            }
        }
    }

    public func send(_ message: sending [String: Any]) async throws {
        try await sendRaw(try LockdownCodec.frame(message))
    }

    public func sendRaw(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    /// Receives an exact byte count from a service that uses a non-plist protocol such as AFC.
    public func receiveRaw(count: Int) async throws -> Data {
        guard count >= 0, count <= AFCPacketCodec.maximumPacketLength else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        while rawBuffer.count < count {
            guard let chunk = try await receiveChunk() else {
                throw LockdownCodec.LockdownError.connectionClosed
            }
            rawBuffer.append(chunk)
        }
        let result = Data(rawBuffer.prefix(count))
        rawBuffer.removeSubrange(0..<count)
        return result
    }

    /// Returns the next complete length-prefixed message, awaiting more bytes as needed.
    public func receiveMessage() async throws -> LockdownMessage {
        while true {
            if let message = try reader.next() { return LockdownMessage(message) }
            guard let chunk = try await receiveChunk() else {
                throw LockdownCodec.LockdownError.connectionClosed
            }
            reader.append(chunk)
        }
    }

    /// One `NWConnection.receive` call, bridged to async. `nil` means the peer closed.
    private func receiveChunk() async throws -> Data? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, any Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1_024) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: nil)
                } else {
                    // Empty, incomplete fragment: treat as a closed tunnel rather than spinning.
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    public func close() {
        withExtendedLifetime(tlsIdentity) { connection.cancel() }
    }
}
