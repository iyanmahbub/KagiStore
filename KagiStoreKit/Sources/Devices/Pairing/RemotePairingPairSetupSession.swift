//
//  RemotePairingPairSetupSession.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// A peer identity authenticated by a completed Pair-Setup SRP exchange and
/// the peer's Ed25519 signature. Its initializer is file-scoped so callers
/// cannot manufacture proof by passing an arbitrary key.
public struct RemotePairingPairSetupPeerProof: Equatable, Sendable {
    public let deviceUDID: String
    public let peerIdentifier: String
    public let publicKey: Data

    fileprivate init(deviceUDID: String, peerIdentifier: String, publicKey: Data) {
        self.deviceUDID = deviceUDID
        self.peerIdentifier = peerIdentifier
        self.publicKey = publicKey
    }
}

/// A fresh host identity created before the Bonjour announcement. The same
/// identifier and IRK must be used by the TXT authentication tag and M6.
public struct RemotePairingPairSetupHostIdentity: Equatable, Sendable {
    public let identifier: String
    public let name: String
    public let model: String
    public let altIRK: Data
    /// Stable, locally administered host address metadata for the M6 identity.
    /// It is not presented as a physical network-interface MAC address.
    let bluetoothAddress: Data
    let serialNumber: String
    let privateKeyData: Data

    public init(
        name: String,
        model: String,
        identifier: String = UUID().uuidString
    ) throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        var generator = SystemRandomNumberGenerator()
        let irk = Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        var address = Data((0..<6).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        // Locally administered + unicast: unique virtual-host metadata without
        // impersonating a globally assigned hardware vendor address.
        address[0] = (address[0] | 0x02) & 0xFE
        let serial = (0..<6).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
            .map { String(format: "%02X", $0) }.joined()
        try self.init(
            name: name,
            model: model,
            identifier: identifier,
            altIRK: irk,
            privateKeyData: signingKey.rawRepresentation,
            bluetoothAddress: address,
            serialNumber: serial)
    }

    /// Creates a fresh host key and identifier for a new Settings
    /// Pair-Setup while retaining the install-scoped IRK used by the host
    /// advertisement implementation.
    public init(
        name: String,
        model: String,
        identifier: String = UUID().uuidString,
        altIRK: Data
    ) throws {
        guard altIRK.count == 16 else {
            throw RemotePairingPairSetupSession.SessionError.invalidPeerIdentity
        }
        let signingKey = Curve25519.Signing.PrivateKey()
        var generator = SystemRandomNumberGenerator()
        var address = Data((0..<6).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        address[0] = (address[0] | 0x02) & 0xFE
        let serial = (0..<6).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
            .map { String(format: "%02X", $0) }.joined()
        try self.init(
            name: name,
            model: model,
            identifier: identifier,
            altIRK: altIRK,
            privateKeyData: signingKey.rawRepresentation,
            bluetoothAddress: address,
            serialNumber: serial)
    }

    /// Restores a legacy host identity representation during migration.
    /// New Settings Pair-Setup runs must create a fresh host identifier/key;
    /// each completed PairingRecord retains the identity needed for its own
    /// authenticated peer connection.
    public init(
        name: String,
        model: String,
        identifier: String,
        altIRK: Data,
        privateKeyData: Data,
        bluetoothAddress: Data,
        serialNumber: String
    ) throws {
        let safeName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasControlCharacters =
            safeName.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            || safeModel.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            || identifier.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        let validSerial =
            serialNumber.utf8.count == 12
            && serialNumber.unicodeScalars.allSatisfy {
                CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0)
            }
        guard !safeName.isEmpty, safeName.utf8.count <= 100,
            !safeModel.isEmpty, safeModel.utf8.count <= 100,
            !identifier.isEmpty, identifier == identifier.trimmingCharacters(in: .whitespacesAndNewlines),
            identifier.utf8.count <= 160, !hasControlCharacters,
            altIRK.count == 16,
            privateKeyData.count == 32,
            (try? Curve25519.Signing.PrivateKey(rawRepresentation: privateKeyData)) != nil,
            bluetoothAddress.count == 6,
            (bluetoothAddress[0] & 0x03) == 0x02,
            validSerial
        else { throw RemotePairingPairSetupSession.SessionError.invalidPeerIdentity }

        self.identifier = identifier
        self.name = safeName
        self.model = safeModel
        self.altIRK = altIRK
        self.privateKeyData = privateKeyData
        self.bluetoothAddress = bluetoothAddress
        self.serialNumber = serialNumber.uppercased()
    }

    /// Encodes the legacy host identity representation for migration and
    /// compatibility tests. New pairing runs persist only the install-scoped
    /// advertisement altIRK; completed PairingRecords retain their own host keys.
    public func persistentRepresentation() throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: [
                "identifier": identifier,
                "name": name,
                "model": model,
                "alt_irk": altIRK,
                "private_key": privateKeyData,
                "bluetooth_address": bluetoothAddress,
                "serial_number": serialNumber,
            ],
            format: .binary,
            options: 0)
    }

    /// Reconstitutes a legacy host identity payload and rejects malformed
    /// lengths, invalid Ed25519 material, and invalid address metadata.
    public init(persistentRepresentation data: Data) throws {
        guard data.count <= 4_096,
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil),
            let values = plist as? [String: Any],
            let identifier = values["identifier"] as? String,
            let name = values["name"] as? String,
            let model = values["model"] as? String,
            let altIRK = values["alt_irk"] as? Data,
            let privateKey = values["private_key"] as? Data,
            let bluetoothAddress = values["bluetooth_address"] as? Data,
            let serialNumber = values["serial_number"] as? String
        else { throw RemotePairingPairSetupSession.SessionError.invalidPeerIdentity }

        try self.init(
            name: name,
            model: model,
            identifier: identifier,
            altIRK: altIRK,
            privateKeyData: privateKey,
            bluetoothAddress: bluetoothAddress,
            serialNumber: serialNumber)
    }

    func makeSigningKey() throws -> Curve25519.Signing.PrivateKey {
        try Curve25519.Signing.PrivateKey(rawRepresentation: privateKeyData)
    }

    /// Pairable-host TXT authentication tag: six reversed bytes from the
    /// little-endian SipHash-2-4 digest, base64 encoded.
    public var pairableHostAuthTag: String? {
        guard let hasher = try? SipHash24(key: Array(altIRK)) else { return nil }
        let digest = SipHash24.bytes(of: hasher.hash(Array(identifier.utf8)))
        return Data(digest.prefix(6).reversed()).base64EncodedString()
    }
}

/// Host-side RemotePairing Pair-Setup M1–M6 state machine.
///
/// This layer consumes TLV8 Pair-Setup payloads. The network host owns framing,
/// sequence validation, handshake negotiation, timeout and UI lifecycle; this
/// state machine never treats a raw socket as authenticated.
public final class RemotePairingPairSetupSession {
    public enum State: Equatable, Sendable {
        case awaitingM1
        case awaitingM3
        case awaitingM5
        case completed
        case failed
    }

    public enum SessionError: Error, Equatable, Sendable {
        case invalidState
        case malformedMessage
        case unsupportedMethod
        case invalidClientProof
        case invalidEncryptedPayload
        case invalidPeerIdentity
        case invalidPeerSignature
        case missingDeviceIdentifier
        case cryptographicFailure
    }

    public struct Result: Equatable, Sendable {
        public let pairingRecord: PairingRecord
        public let peerProof: RemotePairingPairSetupPeerProof
        public let hostIdentifier: String
        public let hostPublicKey: Data
    }

    private enum TLV {
        static let method: UInt8 = 0x00
        static let identifier: UInt8 = 0x01
        static let salt: UInt8 = 0x02
        static let publicKey: UInt8 = 0x03
        static let proof: UInt8 = 0x04
        static let encryptedData: UInt8 = 0x05
        static let state: UInt8 = 0x06
        static let error: UInt8 = 0x07
        static let signature: UInt8 = 0x0A
        static let info: UInt8 = 0x11
    }

    private let srpServer: RemotePairingPairSetupSRPServer
    private let hostMaterial: RemotePairingPairSetupHostIdentity
    private var sessionKey: Data?
    private var hostIdentity: Curve25519.Signing.PrivateKey?
    private var storedState: State = .awaitingM1
    private var storedResult: Result?

    public init(
        setupCode: String,
        hostName: String,
        hostModel: String,
        hostIdentifier: String = UUID().uuidString
    ) throws {
        let identity = try RemotePairingPairSetupHostIdentity(
            name: hostName, model: hostModel, identifier: hostIdentifier)
        try self.init(setupCode: setupCode, hostIdentity: identity)
    }

    public init(
        setupCode: String,
        hostIdentity: RemotePairingPairSetupHostIdentity
    ) throws {
        self.hostMaterial = hostIdentity
        srpServer = try RemotePairingPairSetupSRPServer(setupCode: setupCode)
        self.hostIdentity = try hostIdentity.makeSigningKey()
    }

    public var state: State { storedState }
    public var result: Result? { storedResult }

    /// Consumes one device Pair-Setup TLV and returns the host's next TLV.
    /// M1→M2, M3→M4, M5→M6. Any malformed or unauthenticated message
    /// permanently fails this session and releases transient identity material.
    public func receive(_ data: Data) throws -> Data {
        do {
            switch storedState {
            case .awaitingM1:
                return try receiveM1(data)
            case .awaitingM3:
                return try receiveM3(data)
            case .awaitingM5:
                return try receiveM5(data)
            case .completed, .failed:
                throw SessionError.invalidState
            }
        } catch {
            invalidate()
            if let typed = error as? SessionError { throw typed }
            if let typed = error as? RemotePairingPairSetupSRPServer.ServerError {
                if typed == .invalidClientProof { throw SessionError.invalidClientProof }
            }
            throw SessionError.malformedMessage
        }
    }

    private func receiveM1(_ data: Data) throws -> Data {
        let items = try TLV8.decode(Array(data))
        guard value(TLV.method, items) == [0x00],
            value(TLV.state, items) == [0x01]
        else { throw SessionError.unsupportedMethod }
        let challenge = srpServer.challenge
        storedState = .awaitingM3
        return Data(
            TLV8.encode([
                TLV8.Item(type: TLV.state, value: [0x02]),
                TLV8.Item(type: TLV.salt, value: Array(challenge.salt)),
                TLV8.Item(type: TLV.publicKey, value: Array(challenge.serverPublicKey)),
            ]))
    }

    private func receiveM3(_ data: Data) throws -> Data {
        let items = try TLV8.decode(Array(data))
        guard value(TLV.state, items) == [0x03],
            let clientPublic = value(TLV.publicKey, items),
            clientPublic.count == 384,
            let clientProof = value(TLV.proof, items),
            clientProof.count == 64
        else { throw SessionError.malformedMessage }
        let exchange = try srpServer.verify(
            clientPublicKey: Data(clientPublic),
            clientProof: Data(clientProof))
        sessionKey = exchange.sessionKey
        storedState = .awaitingM5
        return Data(
            TLV8.encode([
                TLV8.Item(type: TLV.state, value: [0x04]),
                TLV8.Item(type: TLV.proof, value: Array(exchange.serverProof)),
            ]))
    }

    private func receiveM5(_ data: Data) throws -> Data {
        let items = try TLV8.decode(Array(data))
        guard value(TLV.state, items) == [0x05],
            let encrypted = value(TLV.encryptedData, items),
            let sessionKey
        else { throw SessionError.malformedMessage }

        let encryptionKey = try deriveKey(
            sessionKey,
            salt: "Pair-Setup-Encrypt-Salt",
            info: "Pair-Setup-Encrypt-Info")
        let controllerSignKey = try deriveKey(
            sessionKey,
            salt: "Pair-Setup-Controller-Sign-Salt",
            info: "Pair-Setup-Controller-Sign-Info")
        let controllerSignBytes = controllerSignKey.withUnsafeBytes { Data($0) }
        let controllerPlaintext = try open(
            Data(encrypted), key: encryptionKey, nonceLabel: "PS-Msg05")
        let controllerItems = try TLV8.decode(Array(controllerPlaintext))
        guard let peerIdentifierBytes = value(TLV.identifier, controllerItems),
            let peerIdentifier = String(bytes: peerIdentifierBytes, encoding: .utf8),
            !peerIdentifier.isEmpty,
            peerIdentifier == peerIdentifier.trimmingCharacters(in: .whitespacesAndNewlines),
            peerIdentifier.utf8.count <= 160,
            !peerIdentifier.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            let peerPublicKey = value(TLV.publicKey, controllerItems),
            peerPublicKey.count == 32,
            let peerSignature = value(TLV.signature, controllerItems),
            peerSignature.count == 64
        else { throw SessionError.invalidPeerIdentity }

        let peerKey = try Curve25519.Signing.PublicKey(rawRepresentation: Data(peerPublicKey))
        let peerTranscript =
            controllerSignBytes
            + Data(peerIdentifier.utf8)
            + Data(peerPublicKey)
        guard peerKey.isValidSignature(Data(peerSignature), for: peerTranscript) else {
            throw SessionError.invalidPeerSignature
        }

        guard let rawInfo = value(TLV.info, controllerItems),
            case .dictionary(let peerInfo) = try OPACK.decode(rawInfo)
        else { throw SessionError.invalidPeerIdentity }
        guard let peerUDID = peerInfo["remotepairing_udid"]?.stringValue,
            !peerUDID.isEmpty,
            peerUDID == peerUDID.trimmingCharacters(in: .whitespacesAndNewlines),
            peerUDID.utf8.count <= 160,
            !peerUDID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw SessionError.missingDeviceIdentifier }
        let peerName = peerInfo["name"]?.stringValue ?? "iPhone"
        let peerModel = peerInfo["model"]?.stringValue
        let peerAltIRK = try Self.requiredPeerAltIRK(in: .dictionary(peerInfo))

        guard let hostIdentity else { throw SessionError.invalidState }
        let hostIdentifier = hostMaterial.identifier
        let hostPublicKey = hostIdentity.publicKey.rawRepresentation
        let hostPrivateKey = hostIdentity.rawRepresentation
        let hostSignKey = try deriveKey(
            sessionKey,
            salt: "Pair-Setup-Accessory-Sign-Salt",
            info: "Pair-Setup-Accessory-Sign-Info")
        let hostSignBytes = hostSignKey.withUnsafeBytes { Data($0) }
        let hostTranscript =
            hostSignBytes
            + Data(hostIdentifier.utf8)
            + hostPublicKey
        let hostSignature = try hostIdentity.signature(for: hostTranscript)

        let hostIRK = hostMaterial.altIRK
        let hostAddress = hostMaterial.bluetoothAddress
        let hostAddressString = hostAddress.map { String(format: "%02X", $0) }.joined(separator: ":")
        let hostInfo: [String: OPACK.Value] = [
            "altIRK": .data(Array(hostIRK)),
            "btAddr": .string(hostAddressString),
            "mac": .data(Array(hostAddress)),
            "remotepairing_serial_number": .string(hostMaterial.serialNumber),
            "accountID": .string(hostIdentifier),
            "model": .string(hostMaterial.model),
            "name": .string(hostMaterial.name),
            "remotepairing_udid": .string(""),
        ]
        let hostInfoBytes = OPACK.encode(.dictionary(hostInfo))
        let hostPlaintext = Data(
            TLV8.encode([
                TLV8.Item(type: TLV.identifier, string: hostIdentifier),
                TLV8.Item(type: TLV.publicKey, value: Array(hostPublicKey)),
                TLV8.Item(type: TLV.signature, value: Array(hostSignature)),
                TLV8.Item(type: TLV.info, value: hostInfoBytes),
            ]))
        let sealed = try seal(hostPlaintext, key: encryptionKey, nonceLabel: "PS-Msg06")

        var plist: [String: Any] = [
            "identifier": hostIdentifier,
            "public_key": hostPublicKey,
            "private_key": hostPrivateKey,
            "alt_irk": hostIRK,
            "peer_udid": peerUDID,
            "peer_name": peerName,
            "peer_identifier": peerIdentifier,
            "peer_public_key": Data(peerPublicKey),
        ]
        if let peerAltIRK { plist["peer_alt_irk"] = peerAltIRK }
        if let peerModel { plist["peer_model"] = peerModel }
        let payload = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .binary, options: 0)
        let record = PairingRecord(
            deviceUDID: peerUDID,
            deviceName: peerName,
            identityKind: .deviceIdentifier,
            tag: String(hostIdentifier.prefix(32)),
            format: .remotePairing,
            payload: payload,
            originDescription: "Computer-free RemotePairing Pair-Setup")
        let peerProof = RemotePairingPairSetupPeerProof(
            deviceUDID: peerUDID,
            peerIdentifier: peerIdentifier,
            publicKey: Data(peerPublicKey))
        storedResult = Result(
            pairingRecord: record,
            peerProof: peerProof,
            hostIdentifier: hostIdentifier,
            hostPublicKey: hostPublicKey)
        storedState = .completed
        self.sessionKey = nil
        self.hostIdentity = nil
        return Data(
            TLV8.encode([
                TLV8.Item(type: TLV.encryptedData, value: Array(sealed)),
                TLV8.Item(type: TLV.state, value: [0x06]),
            ]))
    }

    /// The paired peer's 16-byte IRK is required to authenticate its
    /// Bonjour TXT authTag before connecting to its dynamic service listener.
    static func requiredPeerAltIRK(in peerInfo: OPACK.Value) throws -> Data {
        guard let raw = peerInfo["altIRK"]?.dataValue, raw.count == 16 else {
            throw SessionError.invalidPeerIdentity
        }
        return Data(raw)
    }

    private func value(_ type: UInt8, _ items: [TLV8.Item]) -> [UInt8]? {
        TLV8.uniqueValue(of: type, in: items)
    }

    private func deriveKey(_ key: Data, salt: String, info: String) throws -> SymmetricKey {
        guard key.count == 64 else { throw SessionError.cryptographicFailure }
        return HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key),
            salt: Data(salt.utf8),
            info: Data(info.utf8),
            outputByteCount: 32)
    }

    private func nonce(_ label: String) throws -> ChaChaPoly.Nonce {
        let bytes = Data([0, 0, 0, 0]) + Data(label.utf8)
        guard bytes.count == 12 else { throw SessionError.cryptographicFailure }
        return try ChaChaPoly.Nonce(data: bytes)
    }

    private func open(_ combined: Data, key: SymmetricKey, nonceLabel: String) throws -> Data {
        guard combined.count >= 16 else { throw SessionError.invalidEncryptedPayload }
        do {
            let box = try ChaChaPoly.SealedBox(
                nonce: nonce(nonceLabel),
                ciphertext: Data(combined.dropLast(16)),
                tag: Data(combined.suffix(16)))
            return try ChaChaPoly.open(box, using: key)
        } catch {
            throw SessionError.invalidEncryptedPayload
        }
    }

    private func seal(_ plaintext: Data, key: SymmetricKey, nonceLabel: String) throws -> Data {
        do {
            let box = try ChaChaPoly.seal(plaintext, using: key, nonce: nonce(nonceLabel))
            return box.ciphertext + box.tag
        } catch {
            throw SessionError.cryptographicFailure
        }
    }

    private func invalidate() {
        storedState = .failed
        sessionKey = nil
        hostIdentity = nil
        storedResult = nil
    }
}
