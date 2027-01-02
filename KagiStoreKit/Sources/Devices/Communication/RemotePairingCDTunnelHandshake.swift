//
//  RemotePairingCDTunnelHandshake.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import CoreFoundation
import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Negotiated network parameters returned by the CDTunnel reliable-stream handshake.
public struct RemotePairingCDTunnelInfo: Equatable, Sendable {
    public let clientAddress: String
    public let clientNetmask: String
    public let clientMTU: Int
    public let serverAddress: String
    public let serverRSDPort: UInt16

    public init(
        clientAddress: String, clientNetmask: String, clientMTU: Int,
        serverAddress: String, serverRSDPort: UInt16
    ) {
        self.clientAddress = clientAddress
        self.clientNetmask = clientNetmask
        self.clientMTU = clientMTU
        self.serverAddress = serverAddress
        self.serverRSDPort = serverRSDPort
    }
}

/// CDTunnel handshake framing: eight-byte magic, UInt16 big-endian length, JSON body.
public enum RemotePairingCDTunnelCodec {
    public enum CodecError: Error, Equatable, Sendable {
        case invalidMTU
        case malformedResponse
        case invalidLength
        case invalidIPv6Address(String)
        case invalidIPv6Netmask
    }

    public static let magic = Data("CDTunnel".utf8)
    public static let headerByteCount = 10
    public static let maximumBodyByteCount = Int(UInt16.max)
    public static let minimumIPv6MTU = 1_280
    public static let defaultMTU = 16_000

    /// Encodes the documented clientHandshakeRequest as one complete stream frame.
    public static func makeClientHandshakeRequest(mtu: Int = defaultMTU) throws -> Data {
        guard (minimumIPv6MTU...maximumBodyByteCount).contains(mtu) else {
            throw CodecError.invalidMTU
        }
        let body = try JSONSerialization.data(
            withJSONObject: ["type": "clientHandshakeRequest", "mtu": mtu],
            options: [.sortedKeys]
        )
        return try frame(body: body)
    }

    public static func frame(body: Data) throws -> Data {
        guard !body.isEmpty, body.count <= maximumBodyByteCount else {
            throw CodecError.invalidLength
        }
        var result = magic
        let length = UInt16(body.count)
        result.append(UInt8(length >> 8))
        result.append(UInt8(length & 0xff))
        result.append(body)
        return result
    }

    /// Validates the JSON response after the stream frame has been removed.
    public static func decodeHandshakeResponse(_ body: Data) throws -> RemotePairingCDTunnelInfo {
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: body, options: [])
        } catch {
            throw CodecError.malformedResponse
        }
        guard let root = raw as? [String: Any],
            let client = root["clientParameters"] as? [String: Any],
            let clientAddress = client["address"] as? String,
            let clientNetmask = client["netmask"] as? String,
            let clientMTU = integer(client["mtu"]),
            let serverAddress = root["serverAddress"] as? String,
            let serverPort = integer(root["serverRSDPort"]),
            (minimumIPv6MTU...maximumBodyByteCount).contains(clientMTU),
            (1...Int(UInt16.max)).contains(serverPort)
        else {
            throw CodecError.malformedResponse
        }
        guard ipv6Bytes(clientAddress) != nil else {
            throw CodecError.invalidIPv6Address(clientAddress)
        }
        guard ipv6Bytes(serverAddress) != nil else {
            throw CodecError.invalidIPv6Address(serverAddress)
        }
        guard isContiguousIPv6Netmask(clientNetmask) else {
            throw CodecError.invalidIPv6Netmask
        }
        return RemotePairingCDTunnelInfo(
            clientAddress: clientAddress,
            clientNetmask: clientNetmask,
            clientMTU: clientMTU,
            serverAddress: serverAddress,
            serverRSDPort: UInt16(serverPort)
        )
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let double = number.doubleValue
            guard double.isFinite, double.rounded() == double,
                double >= Double(Int.min), double <= Double(Int.max)
            else { return nil }
            return Int(double)
        }
        if let text = value as? String { return Int(text) }
        return nil
    }

    private static func ipv6Bytes(_ value: String) -> [UInt8]? {
        var address = in6_addr()
        let result = value.withCString { inet_pton(AF_INET6, $0, &address) }
        guard result == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }

    private static func isContiguousIPv6Netmask(_ value: String) -> Bool {
        guard let bytes = ipv6Bytes(value) else { return false }
        var encounteredZero = false
        for byte in bytes {
            for bit in (0..<8).reversed() {
                let isSet = (byte & (1 << bit)) != 0
                if encounteredZero && isSet { return false }
                if !isSet { encounteredZero = true }
            }
        }
        return true
    }
}

/// Incremental decoder for a CDTunnel reliable byte stream. It preserves bytes
/// following the handshake frame for the subsequent packet-stream owner.
public struct RemotePairingCDTunnelFrameDecoder: Sendable {
    public enum DecoderError: Error, Equatable, Sendable {
        case invalidMagic
        case invalidLength
        case bufferLimitExceeded
        case poisoned
    }

    public static let maximumBufferedByteCount =
        (RemotePairingCDTunnelCodec.headerByteCount
            + RemotePairingCDTunnelCodec.maximumBodyByteCount) * 2

    private var buffer = Data()
    private var isPoisoned = false

    public init() {}
    public var bufferedByteCount: Int { buffer.count }
    public var remainingBytes: Data { buffer }

    public mutating func append(_ data: Data) throws {
        guard !isPoisoned else { throw DecoderError.poisoned }
        guard data.count <= Self.maximumBufferedByteCount - buffer.count else {
            poison()
            throw DecoderError.bufferLimitExceeded
        }
        buffer.append(data)
    }

    /// Returns nil until a complete frame is buffered. Consumes exactly one frame.
    public mutating func nextBody() throws -> Data? {
        guard !isPoisoned else { throw DecoderError.poisoned }
        guard buffer.count >= RemotePairingCDTunnelCodec.headerByteCount else { return nil }
        let marker = Data(buffer.prefix(RemotePairingCDTunnelCodec.magic.count))
        guard marker == RemotePairingCDTunnelCodec.magic else {
            poison()
            throw DecoderError.invalidMagic
        }
        let offset = RemotePairingCDTunnelCodec.magic.count
        let length = (Int(buffer[offset]) << 8) | Int(buffer[offset + 1])
        guard length > 0 else {
            poison()
            throw DecoderError.invalidLength
        }
        let frameLength = RemotePairingCDTunnelCodec.headerByteCount + length
        guard buffer.count >= frameLength else { return nil }
        let body = Data(buffer[RemotePairingCDTunnelCodec.headerByteCount..<frameLength])
        buffer.removeSubrange(0..<frameLength)
        return body
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
        isPoisoned = false
    }

    private mutating func poison() {
        buffer.removeAll(keepingCapacity: false)
        isPoisoned = true
    }
}

#if canImport(Network) && canImport(Security)
    /// Performs the CDTunnel handshake over an already authenticated TLS-PSK stream.
    /// The caller must retain this object until completion and own subsequent packet I/O.
    public final class RemotePairingCDTunnelHandshakeClient: @unchecked Sendable {
        public enum HandshakeError: Error, Equatable, Sendable {
            case invalidTimeout
            case alreadyStarted
            case timedOut
            case cancelled
            case streamClosed
        }

        public typealias Completion = @Sendable (Result<RemotePairingCDTunnelInfo, Error>) -> Void

        private let lock = NSLock()
        private let tunnel: any RemotePairingPSKTunnel
        private var decoder = RemotePairingCDTunnelFrameDecoder()
        private var completion: Completion?
        private var timeoutWorkItem: DispatchWorkItem?
        private var started = false
        private var finished = false
        private var storedTrailingBytes = Data()

        public init(tunnel: any RemotePairingPSKTunnel) {
            self.tunnel = tunnel
        }

        /// Bytes received after the handshake response, retained for the next stream layer.
        public var trailingBytes: Data {
            lock.lock()
            defer { lock.unlock() }
            return storedTrailingBytes
        }

        public func start(
            mtu: Int = RemotePairingCDTunnelCodec.defaultMTU,
            timeout: TimeInterval = 10,
            completion: @escaping Completion
        ) {
            guard timeout.isFinite, timeout > 0, timeout <= 30 else {
                completion(.failure(HandshakeError.invalidTimeout))
                return
            }
            let request: Data
            do {
                request = try RemotePairingCDTunnelCodec.makeClientHandshakeRequest(mtu: mtu)
            } catch {
                completion(.failure(error))
                return
            }

            lock.lock()
            guard !started else {
                lock.unlock()
                completion(.failure(HandshakeError.alreadyStarted))
                return
            }
            started = true
            self.completion = completion
            let work = DispatchWorkItem { [weak self] in
                self?.finish(.failure(HandshakeError.timedOut), closeTunnel: true)
            }
            timeoutWorkItem = work
            lock.unlock()

            DispatchQueue.global(qos: .userInitiated).asyncAfter(
                deadline: .now() + timeout, execute: work
            )
            tunnel.send(request) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.receiveNext()
                case .failure(let error):
                    self.finish(.failure(error), closeTunnel: true)
                }
            }
        }

        public func cancel() {
            finish(.failure(HandshakeError.cancelled), closeTunnel: true)
        }

        private func receiveNext() {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            lock.unlock()

            tunnel.receive(
                maximumLength: RemotePairingCDTunnelCodec.maximumBodyByteCount
                    + RemotePairingCDTunnelCodec.headerByteCount
            ) { [weak self] result in
                guard let self else { return }
                switch result {
                case .failure(let error):
                    self.finish(.failure(error), closeTunnel: true)
                case .success(let data):
                    guard !data.isEmpty else {
                        self.finish(.failure(HandshakeError.streamClosed), closeTunnel: true)
                        return
                    }
                    self.lock.lock()
                    guard !self.finished else {
                        self.lock.unlock()
                        return
                    }
                    let decoded: Result<RemotePairingCDTunnelInfo?, Error>
                    do {
                        try self.decoder.append(data)
                        if let body = try self.decoder.nextBody() {
                            let info = try RemotePairingCDTunnelCodec.decodeHandshakeResponse(body)
                            self.storedTrailingBytes = self.decoder.remainingBytes
                            decoded = .success(info)
                        } else {
                            decoded = .success(nil)
                        }
                    } catch {
                        decoded = .failure(error)
                    }
                    self.lock.unlock()

                    switch decoded {
                    case .success(.some(let info)):
                        self.finish(.success(info), closeTunnel: false)
                    case .success(.none):
                        self.receiveNext()
                    case .failure(let error):
                        self.finish(.failure(error), closeTunnel: true)
                    }
                }
            }
        }

        private func finish(
            _ result: Result<RemotePairingCDTunnelInfo, Error>,
            closeTunnel: Bool
        ) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let callback = completion
            completion = nil
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            lock.unlock()

            if closeTunnel { tunnel.cancel() }
            callback?(result)
        }
    }
#endif
