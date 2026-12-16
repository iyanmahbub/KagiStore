// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Dispatch
import Foundation
import KagiStoreMachO
import Network
import Security
import Signing

import KagiStoreMachO
import Signing
import CryptoKit
import Dispatch
import Foundation
import Network
import Security

@_silgen_name("dispatch_data_create")
private func createSecurityDispatchData(
    _ buffer: UnsafeRawPointer,
    _ size: Int,
    _ queue: dispatch_queue_t?,
    _ destructor: UnsafeRawPointer?
) -> dispatch_data_t

public enum PairingTransportMode: String, Sendable, Equatable {
    case classicLockdown
    case remotePairing
}

public enum PairingTransportSelectionError: LocalizedError, Equatable {
    case remotePairingRequiresIOS174
    case remotePairingRecordRequired
    case remotePairingRequired
    case unsupportedVersion(String)

    public var errorDescription: String? {
        switch self {
        case .remotePairingRequiresIOS174:
            "Remote Pairing sessions require iOS 17.4 or later on the target device."
        case .remotePairingRecordRequired:
            "A Remote Pairing record is required for this session."
        case .remotePairingRequired:
            "Targets running iOS 26.4 or later require a Remote Pairing record."
        case .unsupportedVersion(let value):
            "The target iOS version could not be interpreted: \(value)"
        }
    }
}

/// Device-side pairing workflow selected from the target operating-system version.
public enum PairingWorkflowMode: Sendable, Equatable {
    case pairingFileImport
    case remotePairingRequired
    case onDevicePairing
    case unsupportedVersion
}

public enum PairingWorkflowSelector {
    public static func select(forOSVersion text: String) -> PairingWorkflowMode {
        guard let version = Version(text) else { return .unsupportedVersion }
        if version < .minimumRemotePairingVersion { return .unsupportedVersion }
        if version >= .minimumOnDevicePairingVersion { return .onDevicePairing }
        if version >= .minimumRequiredRemotePairingVersion { return .remotePairingRequired }
        return .pairingFileImport
    }
}

public enum PairingTransportSelector {
    public static func select(
        for record: PairingFileRecord,
        targetOSVersion: String? = nil
    ) throws -> PairingTransportMode {
        let versionText = targetOSVersion ?? record.deviceMetadata?.operatingSystemVersion
        let version: Version?
        if let versionText {
            guard let parsed = Version(versionText) else {
                throw PairingTransportSelectionError.unsupportedVersion(versionText)
            }
            version = parsed
        } else {
            version = nil
        }

        let selectedMode: PairingTransportMode
        switch record.format {
        case .lockdown:
            if let version, version >= .minimumRequiredRemotePairingVersion {
                throw PairingTransportSelectionError.remotePairingRequired
            }
            selectedMode = .classicLockdown
        case .remotePairing:
            if let version, version < .minimumRemotePairingVersion {
                throw PairingTransportSelectionError.remotePairingRequiresIOS174
            }
            selectedMode = .remotePairing
        }
        return selectedMode
    }
}

/// Incremental framing for the Remote Pairing JSON control stream.
public enum RemotePairingFrameCodec {
    public static let maximumFrameLength = 65_535
    private static let magic = Data([0x52, 0x50, 0x50, 0x61, 0x69, 0x72, 0x69, 0x6e, 0x67])

    public static func encode(_ envelope: [String: Any]) throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys, .fragmentsAllowed])
        guard !body.isEmpty, body.count <= maximumFrameLength else {
            throw RemotePairingSessionError.frameTooLarge
        }
        var frame = magic
        frame.append(UInt8((body.count >> 8) & 0xff))
        frame.append(UInt8(body.count & 0xff))
        frame.append(body)
        return frame
    }

    public static func decodeHeader(_ header: Data) throws -> Int {
        guard header.count == magic.count + 2,
              header.prefix(magic.count) == magic else {
            throw RemotePairingSessionError.invalidFrame
        }
        let bytes = [UInt8](header.suffix(2))
        let length = Int(bytes[0]) << 8 | Int(bytes[1])
        guard length > 0, length <= maximumFrameLength else {
            throw RemotePairingSessionError.invalidFrame
        }
        return length
    }

    public static func decodeBody(_ body: Data) throws -> [String: Any] {
        guard !body.isEmpty, body.count <= maximumFrameLength,
              let value = try? JSONSerialization.jsonObject(with: body),
              let envelope = value as? [String: Any] else {
            throw RemotePairingSessionError.invalidFrame
        }
        return envelope
    }

    public static func header(for bodyLength: Int) throws -> Data {
        guard bodyLength > 0, bodyLength <= maximumFrameLength else {
            throw RemotePairingSessionError.invalidFrame
        }
        var header = magic
        header.append(UInt8((bodyLength >> 8) & 0xff))
        header.append(UInt8(bodyLength & 0xff))
        return header
    }
}

/// TLV8 reader and writer used by pair verification.
public enum RemotePairingTLV8 {
    public struct Entry: Sendable, Equatable {
        public let type: UInt8
        public let value: Data

        public init(type: UInt8, value: Data) {
            self.type = type
            self.value = value
        }
    }

    public static func encode(_ entries: [Entry]) -> Data {
        var output = Data()
        for entry in entries {
            if entry.value.isEmpty {
                output.append(contentsOf: [entry.type, 0])
                continue
            }
            let value = [UInt8](entry.value)
            var offset = 0
            while offset < value.count {
                let length = min(255, value.count - offset)
                output.append(contentsOf: [entry.type, UInt8(length)])
                output.append(contentsOf: value[offset..<(offset + length)])
                offset += length
            }
        }
        return output
    }

    public static func decode(_ bytes: Data) throws -> [UInt8: Data] {
        var result: [UInt8: Data] = [:]
        let input = [UInt8](bytes)
        var offset = 0
        while offset < input.count {
            guard input.count - offset >= 2 else { throw RemotePairingSessionError.malformedTLV }
            let type = input[offset]
            let length = Int(input[offset + 1])
            offset += 2
            guard input.count - offset >= length else { throw RemotePairingSessionError.malformedTLV }
            result[type, default: Data()].append(contentsOf: input[offset..<(offset + length)])
            offset += length
        }
        return result
    }
}

/// Client-side pair-verify state. The resulting shared secret is only exposed to the session transport.
public struct RemotePairingPairVerifier: Sendable {
    private let identity: RemotePairingIdentity
    private let ephemeralPrivateKey: Curve25519.KeyAgreement.PrivateKey
    private let ephemeralPublicKey: Data
    private var sharedSecret: Data?
    private var verifyKey: SymmetricKey?

    public init(identity: RemotePairingIdentity) {
        self.identity = identity
        let key = Curve25519.KeyAgreement.PrivateKey()
        ephemeralPrivateKey = key
        ephemeralPublicKey = key.publicKey.rawRepresentation
    }

    public var initialTLV: Data {
        RemotePairingTLV8.encode([
            .init(type: 0x06, value: Data([0x01])),
            .init(type: 0x03, value: ephemeralPublicKey)
        ])
    }

    public mutating func makeVerificationTLV(from deviceTLV: Data) throws -> Data {
        let values = try RemotePairingTLV8.decode(deviceTLV)
        guard values[0x07] == nil,
              values[0x06] == Data([0x02]),
              let peerBytes = values[0x03], peerBytes.count == 32 else {
            throw RemotePairingSessionError.pairVerificationRejected
        }
        let peerKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerBytes)
        let secret = try ephemeralPrivateKey.sharedSecretFromKeyAgreement(with: peerKey)
        let secretData = secret.withUnsafeBytes { Data($0) }
        sharedSecret = secretData
        verifyKey = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secretData),
            salt: Data("Pair-Verify-Encrypt-Salt".utf8),
            info: Data("Pair-Verify-Encrypt-Info".utf8),
            outputByteCount: 32
        )

        var signedMessage = ephemeralPublicKey
        signedMessage.append(contentsOf: identity.identifier.utf8)
        signedMessage.append(peerBytes)
        let signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: identity.privateKey)
        let signature = try signingKey.signature(for: signedMessage)
        let plaintext = RemotePairingTLV8.encode([
            .init(type: 0x01, value: Data(identity.identifier.utf8)),
            .init(type: 0x0a, value: signature)
        ])
        guard let verifyKey,
              let nonce = try? ChaChaPoly.Nonce(data: Data([0, 0, 0, 0]) + Data("PV-Msg03".utf8)) else {
            throw RemotePairingSessionError.pairVerificationRejected
        }
        let sealed = try ChaChaPoly.seal(
            plaintext,
            using: verifyKey,
            nonce: nonce,
            authenticating: Data()
        )
        var encrypted = sealed.ciphertext
        encrypted.append(sealed.tag)
        return RemotePairingTLV8.encode([
            .init(type: 0x06, value: Data([0x03])),
            .init(type: 0x05, value: encrypted)
        ])
    }

    public mutating func acceptVerificationResponse(_ deviceTLV: Data) throws -> Data {
        let values = try RemotePairingTLV8.decode(deviceTLV)
        guard values[0x07] == nil,
              values[0x06] == Data([0x04]),
              let sharedSecret else {
            throw RemotePairingSessionError.pairVerificationRejected
        }
        return sharedSecret
    }
}

/// Encrypts request/response envelopes after pair verification.
public struct RemotePairingEncryptedMessageCodec: Sendable {
    private let clientKey: SymmetricKey
    private let serverKey: SymmetricKey
    private var encryptedSequence: UInt64 = 0

    public init(sharedSecret: Data) throws {
        guard sharedSecret.count == 32 else { throw RemotePairingSessionError.pairVerificationRejected }
        clientKey = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: sharedSecret),
            salt: Data(repeating: 0, count: 64),
            info: Data("ClientEncrypt-main".utf8),
            outputByteCount: 32
        )
        serverKey = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: sharedSecret),
            salt: Data(repeating: 0, count: 64),
            info: Data("ServerEncrypt-main".utf8),
            outputByteCount: 32
        )
    }

    public mutating func encodeRequest(_ request: [String: Any], sequenceNumber: Int) throws -> [String: Any] {
        let clear = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys, .fragmentsAllowed])
        guard let nonce = Self.nonce(for: encryptedSequence) else {
            throw RemotePairingSessionError.invalidFrame
        }
        let box = try ChaChaPoly.seal(clear, using: clientKey, nonce: nonce, authenticating: Data())
        var ciphertext = box.ciphertext
        ciphertext.append(box.tag)
        let encoded = ciphertext.base64EncodedString()
        return [
            "message": ["streamEncrypted": ["_0": encoded]],
            "originatedBy": "host",
            "sequenceNumber": sequenceNumber
        ]
    }

    public mutating func decodeResponse(_ envelope: [String: Any]) throws -> [String: Any] {
        guard let message = envelope["message"] as? [String: Any],
              let encrypted = message["streamEncrypted"] as? [String: Any],
              let encoded = encrypted["_0"] as? String,
              let ciphertext = Data(base64Encoded: encoded), ciphertext.count >= 16 else {
            throw RemotePairingSessionError.missingControlPayload
        }
        guard let nonce = Self.nonce(for: encryptedSequence) else {
            throw RemotePairingSessionError.invalidFrame
        }
        let box = try ChaChaPoly.SealedBox(
            nonce: nonce,
            ciphertext: Data(ciphertext.dropLast(16)),
            tag: Data(ciphertext.suffix(16))
        )
        let clear = try ChaChaPoly.open(box, using: serverKey, authenticating: Data())
        guard let response = try JSONSerialization.jsonObject(with: clear) as? [String: Any] else {
            throw RemotePairingSessionError.missingControlPayload
        }
        encryptedSequence &+= 1
        return response
    }

    private static func nonce(for sequence: UInt64) -> ChaChaPoly.Nonce? {
        var counter = sequence.littleEndian
        let prefix = withUnsafeBytes(of: &counter) { Data($0) }
        return try? ChaChaPoly.Nonce(data: prefix + Data(repeating: 0, count: 4))
    }
}

/// CDTunnel handshake framing and response fields.
public enum CDTunnelFrameCodec {
    private static let magic = Data([0x43, 0x44, 0x54, 0x75, 0x6e, 0x6e, 0x65, 0x6c])

    public struct Parameters: Sendable, Equatable {
        public let clientAddress: String
        public let serverAddress: String
        public let serverDiscoveryPort: UInt16
        public let mtu: UInt16
    }

    public static func encodeHandshakeRequest(mtu: UInt16 = 1_280) throws -> Data {
        let body = try JSONSerialization.data(
            withJSONObject: ["type": "clientHandshakeRequest", "mtu": Int(mtu)],
            options: [.sortedKeys]
        )
        guard body.count <= Int(UInt16.max) else { throw RemotePairingSessionError.invalidFrame }
        var frame = magic
        frame.append(UInt8((body.count >> 8) & 0xff))
        frame.append(UInt8(body.count & 0xff))
        frame.append(body)
        return frame
    }

    public static func decodeHandshakeResponse(_ body: Data) throws -> Parameters {
        guard let value = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let clientParameters = value["clientParameters"] as? [String: Any],
              let clientAddress = clientParameters["address"] as? String,
              let serverAddress = value["serverAddress"] as? String,
              let rawPort = value["serverRSDPort"] as? NSNumber,
              rawPort.intValue > 0, rawPort.intValue <= Int(UInt16.max) else {
            throw RemotePairingSessionError.tunnelHandshakeRejected
        }
        let rawMTU = (clientParameters["mtu"] as? NSNumber)?.intValue ?? 1_280
        guard rawMTU >= 576, rawMTU <= Int(UInt16.max) else {
            throw RemotePairingSessionError.tunnelHandshakeRejected
        }
        return Parameters(
            clientAddress: clientAddress,
            serverAddress: serverAddress,
            serverDiscoveryPort: UInt16(rawPort.intValue),
            mtu: UInt16(rawMTU)
        )
    }

    public static func decodeFrameHeader(_ header: Data) throws -> Int {
        guard header.count == 10, header.prefix(8) == magic else {
            throw RemotePairingSessionError.tunnelHandshakeRejected
        }
        let bytes = [UInt8](header.suffix(2))
        let length = Int(bytes[0]) << 8 | Int(bytes[1])
        guard length > 0 else { throw RemotePairingSessionError.tunnelHandshakeRejected }
        return length
    }
}

public struct RemotePairingControlResult: Sendable, Equatable {
    public let listenerPort: UInt16
    public let sharedSecret: Data
    public let peerMetadata: [String: String]
}

/// Runs pair verification and requests an encrypted device-side tunnel listener.
public actor RemotePairingControlSession {
    private let stream: RemotePairingWireConnection
    private var sequenceNumber = 0
    private var verifier: RemotePairingPairVerifier
    private var cryptor: RemotePairingEncryptedMessageCodec?
    private let identity: RemotePairingIdentity

    private init(stream: RemotePairingWireConnection, identity: RemotePairingIdentity) {
        self.stream = stream
        self.identity = identity
        verifier = RemotePairingPairVerifier(identity: identity)
    }

    public static func connect(
        host: String,
        port: UInt16 = 49_152,
        identity: RemotePairingIdentity,
        timeout: TimeInterval = 12
    ) async throws -> (RemotePairingControlSession, RemotePairingControlResult) {
        let stream = RemotePairingWireConnection(host: host, port: port)
        do {
            try await stream.start(timeout: timeout)
            let session = RemotePairingControlSession(stream: stream, identity: identity)
            let result = try await session.verifyAndCreateListener(timeout: timeout)
            return (session, result)
        } catch {
            await stream.close()
            throw error
        }
    }

    public func close() async {
        await stream.close()
        cryptor = nil
    }

    private func verifyAndCreateListener(timeout: TimeInterval) async throws -> RemotePairingControlResult {
        try await sendPlain([
            "request": ["_0": ["handshake": ["_0": [
                "hostOptions": ["attemptPairVerify": true],
                "wireProtocolVersion": 19
            ]]]]
        ])
        let greeting = try await stream.receiveFrame(timeout: timeout)
        let greetingPayload = Self.dictionary(greeting.values, at: ["message", "plain", "_0", "response", "_1", "handshake", "_0"])
        guard let greetingPayload else { throw RemotePairingSessionError.missingControlPayload }
        let metadata = Self.stringDictionary(greetingPayload["peerDeviceInfo"] as? [String: Any] ?? [:])

        try await sendPairingData(verifier.initialTLV, startNewSession: true)
        let first = try await receivePairingData(timeout: timeout)
        let verificationTLV = try verifier.makeVerificationTLV(from: first)
        try await sendPairingData(verificationTLV, startNewSession: false)
        let final = try await receivePairingData(timeout: timeout)
        let sharedSecret = try verifier.acceptVerificationResponse(final)
        cryptor = try RemotePairingEncryptedMessageCodec(sharedSecret: sharedSecret)

        guard var cryptor else { throw RemotePairingSessionError.pairVerificationRejected }
        let request: [String: Any] = ["request": ["_0": ["createListener": [
            "key": sharedSecret.base64EncodedString(),
            "transportProtocolType": "tcp"
        ]]]]
        let envelope = try cryptor.encodeRequest(request, sequenceNumber: sequenceNumber)
        self.cryptor = cryptor
        sequenceNumber += 1
        try await stream.sendFrame(RemotePairingEnvelope(values: envelope))
        let responseEnvelope = try await stream.receiveFrame(timeout: timeout)
        guard var activeCryptor = self.cryptor else { throw RemotePairingSessionError.missingControlPayload }
        let response = try activeCryptor.decodeResponse(responseEnvelope.values)
        self.cryptor = activeCryptor
        guard let listener = Self.dictionary(response, at: ["response", "_1", "createListener"]),
              let number = listener["port"] as? NSNumber,
              number.intValue > 0, number.intValue <= Int(UInt16.max) else {
            throw RemotePairingSessionError.remoteRejected("No tunnel listener port was returned.")
        }
        return RemotePairingControlResult(
            listenerPort: UInt16(number.intValue),
            sharedSecret: sharedSecret,
            peerMetadata: metadata
        )
    }

    private func sendPairingData(_ data: Data, startNewSession: Bool) async throws {
        try await sendPlain(["event": ["_0": ["pairingData": ["_0": [
            "data": data.base64EncodedString(),
            "kind": "verifyManualPairing",
            "startNewSession": startNewSession
        ]]]]])
    }

    private func receivePairingData(timeout: TimeInterval) async throws -> Data {
        let envelope = try await stream.receiveFrame(timeout: timeout)
        guard let event = Self.dictionary(envelope.values, at: ["message", "plain", "_0", "event", "_0"]) else {
            throw RemotePairingSessionError.missingControlPayload
        }
        guard let pairingData = event["pairingData"] as? [String: Any],
              let payload = pairingData["_0"] as? [String: Any],
              let encoded = payload["data"] as? String,
              let data = Data(base64Encoded: encoded) else {
            if let rejection = event["pairingRejectedWithError"] {
                throw RemotePairingSessionError.remoteRejected(String(describing: rejection))
            }
            throw RemotePairingSessionError.missingControlPayload
        }
        return data
    }

    private func sendPlain(_ payload: [String: Any]) async throws {
        let envelope: [String: Any] = [
            "message": ["plain": ["_0": payload]],
            "originatedBy": "host",
            "sequenceNumber": sequenceNumber
        ]
        sequenceNumber += 1
        try await stream.sendFrame(RemotePairingEnvelope(values: envelope))
    }

    private static func dictionary(_ root: [String: Any], at path: [String]) -> [String: Any]? {
        var current: Any = root
        for key in path {
            guard let dictionary = current as? [String: Any], let next = dictionary[key] else { return nil }
            current = next
        }
        return current as? [String: Any]
    }

    private static func stringDictionary(_ values: [String: Any]) -> [String: String] {
        values.compactMapValues { value in
            if let string = value as? String { return string }
            if let number = value as? NSNumber { return number.stringValue }
            return nil
        }
    }
}

/// Establishes a TLS-PSK connection and negotiates the CDTunnel packet parameters.
public actor RemotePairingTunnelSession {
    private let stream: RemotePairingWireConnection
    public let parameters: CDTunnelFrameCodec.Parameters

    private init(stream: RemotePairingWireConnection, parameters: CDTunnelFrameCodec.Parameters) {
        self.stream = stream
        self.parameters = parameters
    }

    public static func connect(
        host: String,
        port: UInt16,
        preSharedKey: Data,
        timeout: TimeInterval = 15
    ) async throws -> RemotePairingTunnelSession {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let keyBytes = [UInt8](preSharedKey)
        guard let keyDispatchData = keyBytes.withUnsafeBufferPointer({ buffer -> dispatch_data_t? in
            guard let baseAddress = buffer.baseAddress else { return nil }
            return createSecurityDispatchData(baseAddress, buffer.count, nil, nil)
        }) else {
            throw RemotePairingSessionError.invalidServiceResponse("The tunnel pre-shared key is empty.")
        }
        let identityDispatchData = withUnsafePointer(to: UInt8.zero) {
            createSecurityDispatchData($0, 0, nil, nil)
        }
        sec_protocol_options_add_pre_shared_key(
            tls.securityProtocolOptions,
            keyDispatchData,
            identityDispatchData
        )
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        let stream = RemotePairingWireConnection(host: host, port: port, parameters: parameters)
        do {
            try await stream.start(timeout: timeout)
            try await stream.sendRaw(CDTunnelFrameCodec.encodeHandshakeRequest())
            let header = try await stream.receiveRaw(count: 10, timeout: timeout)
            let bodyLength = try CDTunnelFrameCodec.decodeFrameHeader(header)
            let body = try await stream.receiveRaw(count: bodyLength, timeout: timeout)
            let tunnelParameters = try CDTunnelFrameCodec.decodeHandshakeResponse(body)
            return RemotePairingTunnelSession(stream: stream, parameters: tunnelParameters)
        } catch {
            await stream.close()
            throw error
        }
    }

    public func close() async { await stream.close() }
}

/// Owns a verified control channel and its corresponding encrypted packet tunnel.
public actor RemotePairingDeviceSession {
    public let parameters: CDTunnelFrameCodec.Parameters
    public let peerMetadata: [String: String]
    public let serviceCatalog: RemoteServiceCatalog
    private let control: RemotePairingControlSession
    private let tunnel: RemotePairingTunnelSession
    private let serviceDiscovery: RemoteServiceDiscoveryClient

    private init(
        control: RemotePairingControlSession,
        tunnel: RemotePairingTunnelSession,
        serviceDiscovery: RemoteServiceDiscoveryClient,
        serviceCatalog: RemoteServiceCatalog,
        controlResult: RemotePairingControlResult
    ) {
        self.control = control
        self.tunnel = tunnel
        self.serviceDiscovery = serviceDiscovery
        self.serviceCatalog = serviceCatalog
        parameters = tunnel.parameters
        peerMetadata = controlResult.peerMetadata
    }

    public static func connect(
        host: String = AFCTunnelInstaller.defaultHost,
        record: PairingFileRecord,
        targetOSVersion: String? = nil
    ) async throws -> RemotePairingDeviceSession {
        guard try PairingTransportSelector.select(for: record, targetOSVersion: targetOSVersion) == .remotePairing else {
            throw PairingTransportSelectionError.remotePairingRecordRequired
        }
        let identity = try PairingFileValidator.remotePairingIdentity(from: record)
        let (control, result) = try await RemotePairingControlSession.connect(
            host: host,
            port: identity.servicePort ?? 49_152,
            identity: identity
        )
        var tunnel: RemotePairingTunnelSession?
        do {
            let openedTunnel = try await RemotePairingTunnelSession.connect(
                host: host,
                port: result.listenerPort,
                preSharedKey: result.sharedSecret
            )
            tunnel = openedTunnel
            let serviceDiscovery = RemoteServiceDiscoveryClient(
                host: host,
                port: openedTunnel.parameters.serverDiscoveryPort
            )
            let catalog = try await serviceDiscovery.discoverServices()
            return RemotePairingDeviceSession(
                control: control,
                tunnel: openedTunnel,
                serviceDiscovery: serviceDiscovery,
                serviceCatalog: catalog,
                controlResult: result
            )
        } catch {
            await tunnel?.close()
            await control.close()
            throw error
        }
    }

    public func openService(named name: String) async throws -> LockdownConnection {
        try await serviceDiscovery.openService(name, in: serviceCatalog)
    }

    public func close() async {
        await tunnel.close()
        await control.close()
    }
}

actor RemotePairingWireConnection {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "app.kagistore.remote-pairing")
    private var buffer = Data()

    init(host: String, port: UInt16, parameters: NWParameters = .tcp) {
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 49_152,
            using: parameters
        )
    }

    func start(timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let gate = RemotePairingContinuationGate()
            connection.stateUpdateHandler = RemotePairingNetworkCallbacks.stateUpdate(gate, continuation)
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + max(0.1, timeout)) {
                gate.resume(.failure(RemotePairingSessionError.invalidFrame), continuation: continuation)
            }
        }
    }

    func sendFrame(_ envelope: RemotePairingEnvelope) async throws {
        try await sendRaw(RemotePairingFrameCodec.encode(envelope.values))
    }

    func sendRaw(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            RemotePairingNetworkCallbacks.send(data, over: connection, continuation: continuation)
        }
    }

    func receiveFrame(timeout: TimeInterval) async throws -> RemotePairingEnvelope {
        let header = try await receiveRaw(count: 11, timeout: timeout)
        let bodyLength = try RemotePairingFrameCodec.decodeHeader(header)
        let values = try RemotePairingFrameCodec.decodeBody(await receiveRaw(count: bodyLength, timeout: timeout))
        return RemotePairingEnvelope(values: values)
    }

    func receiveRaw(count: Int, timeout: TimeInterval) async throws -> Data {
        guard count >= 0, count <= RemotePairingFrameCodec.maximumFrameLength + 11 else {
            throw RemotePairingSessionError.invalidFrame
        }
        while buffer.count < count {
            let chunk = try await receiveChunk(timeout: timeout)
            guard !chunk.isEmpty else { throw RemotePairingSessionError.invalidFrame }
            buffer.append(chunk)
        }
        let result = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return result
    }

    func close() {
        connection.cancel()
        buffer.removeAll(keepingCapacity: false)
    }

    private func receiveChunk(timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
            let gate = RemotePairingDataContinuationGate()
            RemotePairingNetworkCallbacks.receive(from: connection, gate: gate, continuation: continuation)
            queue.asyncAfter(deadline: .now() + max(0.1, timeout)) {
                gate.resume(.failure(RemotePairingSessionError.invalidFrame), continuation: continuation)
            }
        }
    }
}

private enum RemotePairingNetworkCallbacks {
    nonisolated static func stateUpdate(
        _ gate: RemotePairingContinuationGate,
        _ continuation: CheckedContinuation<Void, any Error>
    ) -> @Sendable (NWConnection.State) -> Void {
        { state in
            switch state {
            case .ready:
                gate.resume(.success(()), continuation: continuation)
            case .failed(let error):
                gate.resume(.failure(error), continuation: continuation)
            case .cancelled:
                gate.resume(.failure(RemotePairingSessionError.invalidFrame), continuation: continuation)
            default:
                break
            }
        }
    }

    nonisolated static func send(
        _ data: Data,
        over connection: NWConnection,
        continuation: CheckedContinuation<Void, any Error>
    ) {
        connection.send(content: data, completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        })
    }

    nonisolated static func receive(
        from connection: NWConnection,
        gate: RemotePairingDataContinuationGate,
        continuation: CheckedContinuation<Data, any Error>
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1_024) { data, _, complete, error in
            if let error {
                gate.resume(.failure(error), continuation: continuation)
            } else if let data, !data.isEmpty {
                gate.resume(.success(data), continuation: continuation)
            } else if complete {
                gate.resume(.success(Data()), continuation: continuation)
            } else {
                gate.resume(.failure(RemotePairingSessionError.invalidFrame), continuation: continuation)
            }
        }
    }
}

struct RemotePairingEnvelope: @unchecked Sendable {
    let values: [String: Any]
}

private final class RemotePairingDataContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func resume(_ result: Result<Data, any Error>, continuation: CheckedContinuation<Data, any Error>) {
        lock.lock()
        let shouldResume = !resumed
        resumed = true
        lock.unlock()
        if shouldResume { continuation.resume(with: result) }
    }
}

private final class RemotePairingContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func resume(_ result: Result<Void, any Error>, continuation: CheckedContinuation<Void, any Error>) {
        lock.lock()
        let shouldResume = !resumed
        resumed = true
        lock.unlock()
        if shouldResume { continuation.resume(with: result) }
    }
}

public enum RemotePairingSessionError: LocalizedError, Equatable {
    case frameTooLarge
    case invalidFrame
    case malformedTLV
    case pairVerificationRejected
    case missingControlPayload
    case remoteRejected(String)
    case tunnelHandshakeRejected
    case invalidServiceResponse(String)

    public var errorDescription: String? {
        switch self {
        case .frameTooLarge: "The Remote Pairing control message exceeds the supported frame size."
        case .invalidFrame: "The device sent an invalid Remote Pairing frame."
        case .malformedTLV: "The device sent malformed pair-verification data."
        case .pairVerificationRejected: "The device rejected the Remote Pairing identity."
        case .missingControlPayload: "The Remote Pairing response did not contain the expected payload."
        case .remoteRejected(let reason): "The device rejected the Remote Pairing request: \(reason)"
        case .tunnelHandshakeRejected: "The device rejected the encrypted tunnel handshake."
        case .invalidServiceResponse(let reason): "The device service response was invalid: \(reason)"
        }
    }
}

private struct Version: Comparable {
    static let minimumRemotePairingVersion = Version(components: [17, 4])
    static let minimumRequiredRemotePairingVersion = Version(components: [26, 4])
    static let minimumOnDevicePairingVersion = Version(components: [27, 0])

    let components: [Int]

    private init(components: [Int]) {
        self.components = components
    }

    init?(_ text: String) {
        let pieces = text.split(whereSeparator: { !$0.isNumber })
        let components = pieces.compactMap { Int($0) }
        guard !pieces.isEmpty, components.count == pieces.count else { return nil }
        self.components = components
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        let width = max(lhs.components.count, rhs.components.count)
        for index in 0..<width {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}
