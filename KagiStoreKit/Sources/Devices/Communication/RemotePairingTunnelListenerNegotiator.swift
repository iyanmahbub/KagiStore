//
//  RemotePairingTunnelListenerNegotiator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network)
    import Network

    /// Transport requested from the device when creating a tunnel listener.
    public enum RemotePairingTunnelTransportProtocol: String, Sendable, Equatable {
        case tcp
        case quic
    }

    /// Validated metadata returned by the authenticated createListener response.
    /// The public key is retained as DER bytes for the tunnel security layer.
    public struct RemotePairingTunnelListenerResponse: Equatable, Sendable {
        public let port: UInt16
        public let deviceRawPublicKey: Data
        public let serviceName: String

        public init(port: UInt16, deviceRawPublicKey: Data, serviceName: String) {
            self.port = port
            self.deviceRawPublicKey = deviceRawPublicKey
            self.serviceName = serviceName
        }
    }

    /// Requests and validates a TCP tunnel listener over the authenticated raw-socket
    /// RPPairing profile. This negotiates listener metadata; it does not establish TLS.
    public final class RemotePairingTunnelListenerNegotiator: @unchecked Sendable {
        public enum State: Equatable, Sendable {
            case idle
            case requesting
            case ready(port: UInt16)
            case failed
            case cancelled
        }

        public enum NegotiationError: Error, Equatable, Sendable {
            case alreadyStarted
            case invalidPairVerifySession
            case invalidTimeout
            case malformedResponse
            case invalidPort
            case timedOut
            case cancelled
        }

        public typealias Completion = @Sendable (Result<UInt16, Error>) -> Void

        private let lock = NSLock()
        private let channel: RemotePairingTCPControlChannel
        private let transportProtocolType: RemotePairingTunnelTransportProtocol
        private var storedState: State = .idle
        private var storedListenerResponse: RemotePairingTunnelListenerResponse?
        private var completion: Completion?
        private var timeoutWorkItem: DispatchWorkItem?

        public init(
            channel: RemotePairingTCPControlChannel,
            transportProtocolType: RemotePairingTunnelTransportProtocol = .tcp
        ) {
            self.channel = channel
            self.transportProtocolType = transportProtocolType
        }

        public var listenerResponse: RemotePairingTunnelListenerResponse? {
            lock.lock()
            defer { lock.unlock() }
            return storedListenerResponse
        }

        public var state: State {
            lock.lock()
            defer { lock.unlock() }
            return storedState
        }

        /// Starts exactly one createListener request using the Pair-Verify shared
        /// secret as the listener key. The caller must already have verified the peer.
        public func start(
            after pairVerifySession: RemotePairingPairVerifySession,
            timeout: TimeInterval = 12,
            completion: @escaping Completion
        ) {
            guard timeout.isFinite, timeout > 0, timeout <= 30 else {
                completion(.failure(NegotiationError.invalidTimeout))
                return
            }
            guard pairVerifySession.state == .verified,
                let sharedSecret = pairVerifySession.authenticatedSharedSecret,
                sharedSecret.count == 32
            else {
                completion(.failure(NegotiationError.invalidPairVerifySession))
                return
            }

            lock.lock()
            guard storedState == .idle else {
                lock.unlock()
                completion(.failure(NegotiationError.alreadyStarted))
                return
            }
            storedState = .requesting
            self.completion = completion
            let timeoutWork = DispatchWorkItem { [weak self] in
                self?.fail(NegotiationError.timedOut, cancelChannel: true)
            }
            timeoutWorkItem = timeoutWork
            lock.unlock()

            do {
                try channel.enableEncryptedStream(after: pairVerifySession)
                let payload = try Self.makeCreateListenerRequest(
                    sharedSecret: sharedSecret,
                    transportProtocolType: transportProtocolType)
                channel.sendEncryptedRequest(jsonPayload: payload) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .failure(let error):
                        self.fail(error, cancelChannel: true)
                    case .success:
                        self.channel.receiveNext { [weak self] receiveResult in
                            guard let self else { return }
                            switch receiveResult {
                            case .failure(let error):
                                self.fail(error, cancelChannel: true)
                            case .success(let envelope):
                                do {
                                    let plaintext = try self.channel.decryptEncryptedResponse(envelope)
                                    let response = try Self.listenerResponse(from: plaintext)
                                    self.succeed(response)
                                } catch {
                                    self.fail(error, cancelChannel: true)
                                }
                            }
                        }
                    }
                }
                DispatchQueue.global(qos: .userInitiated).asyncAfter(
                    deadline: .now() + timeout, execute: timeoutWork)
            } catch {
                fail(error, cancelChannel: true)
            }
        }

        /// Cancels an in-flight negotiation and closes the associated control channel.
        public func cancel() {
            fail(NegotiationError.cancelled, cancelChannel: true, cancelled: true)
        }

        /// Exact raw-socket RPPairing request shape. The key is the original
        /// Pair-Verify X25519 shared secret, not either derived directional AEAD key.
        public static func makeCreateListenerRequest(
            sharedSecret: Data,
            transportProtocolType: RemotePairingTunnelTransportProtocol = .tcp
        ) throws -> Data {
            guard sharedSecret.count == 32 else {
                throw NegotiationError.invalidPairVerifySession
            }
            let object: [String: Any] = [
                "request": [
                    "_0": [
                        "createListener": [
                            "key": sharedSecret.base64EncodedString(),
                            "transportProtocolType": transportProtocolType.rawValue,
                        ]
                    ]
                ]
            ]
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        }

        /// Validates the complete response._1.createListener payload, including
        /// the device public key and service name required by the tunnel trust layer.
        public static func listenerResponse(from plaintext: Data) throws -> RemotePairingTunnelListenerResponse {
            let parsed: Any
            do {
                parsed = try JSONSerialization.jsonObject(with: plaintext, options: [])
            } catch {
                throw NegotiationError.malformedResponse
            }
            guard let root = RemotePairingJSON(any: parsed),
                let rawPort = root.value(at: ["response", "_1", "createListener", "port"]),
                let rawKey = root.value(at: ["response", "_1", "createListener", "deviceRawPublicKey"]),
                let rawService = root.value(at: ["response", "_1", "createListener", "serviceName"])
            else {
                throw NegotiationError.malformedResponse
            }
            guard let number = rawPort.numberValue,
                number.isFinite, number.rounded() == number,
                number >= 1, number <= Double(UInt16.max)
            else {
                throw NegotiationError.invalidPort
            }
            guard let encodedKey = rawKey.stringValue,
                let publicKey = Data(base64Encoded: encodedKey),
                (32...4_096).contains(publicKey.count),
                let serviceName = rawService.stringValue,
                !serviceName.isEmpty,
                serviceName.utf8.count <= 255,
                !serviceName.contains("\0")
            else {
                throw NegotiationError.malformedResponse
            }
            return RemotePairingTunnelListenerResponse(
                port: UInt16(number),
                deviceRawPublicKey: publicKey,
                serviceName: serviceName
            )
        }

        /// Compatibility accessor for callers that only need the listener port.
        public static func listenerPort(from plaintext: Data) throws -> UInt16 {
            try listenerResponse(from: plaintext).port
        }

        private func succeed(_ response: RemotePairingTunnelListenerResponse) {
            lock.lock()
            guard storedState == .requesting else {
                lock.unlock()
                return
            }
            storedState = .ready(port: response.port)
            storedListenerResponse = response
            let callback = completion
            completion = nil
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            lock.unlock()
            callback?(.success(response.port))
        }

        private func fail(_ error: Error, cancelChannel: Bool, cancelled: Bool = false) {
            lock.lock()
            guard storedState == .requesting else {
                lock.unlock()
                return
            }
            storedState = cancelled ? .cancelled : .failed
            let callback = completion
            completion = nil
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            lock.unlock()
            if cancelChannel { channel.cancel() }
            callback?(.failure(error))
        }
    }
#endif
