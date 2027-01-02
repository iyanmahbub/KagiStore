//
//  RemotePairingPairVerifySession.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Host and peer identity material for the RPPairing verifyManualPairing profile.
/// The peer signing key must come from a separately authenticated pairing source;
/// it is never inferred from a UDID or an advertisement identifier.
public struct RemotePairingPairVerifyCredential {
    fileprivate let hostIdentifier: String
    fileprivate let hostSigningKey: Curve25519.Signing.PrivateKey
    fileprivate let peerIdentifier: String
    fileprivate let peerSigningKey: Curve25519.Signing.PublicKey

    public init(
        hostIdentifier: String,
        hostPrivateKey: Data,
        peerIdentifier: String,
        peerPublicKey: Data
    ) throws {
        guard !hostIdentifier.isEmpty, hostIdentifier.utf8.count <= 160,
            !peerIdentifier.isEmpty, peerIdentifier.utf8.count <= 160,
            let hostKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: hostPrivateKey),
            let peerKey = try? Curve25519.Signing.PublicKey(rawRepresentation: peerPublicKey)
        else { throw RemotePairingPairVerifyError.invalidCredential }
        self.hostIdentifier = hostIdentifier
        hostSigningKey = hostKey
        self.peerIdentifier = peerIdentifier
        peerSigningKey = peerKey
    }

    /// Builds the host half from an imported RemotePairing identity plist.
    /// The peer public key remains explicit because the host identity plist
    /// does not prove which device signing key belongs to the peer.
    public init(record: PairingRecord, peerIdentifier: String, peerPublicKey: Data) throws {
        guard record.format == .remotePairing,
            let plist = try? PropertyListSerialization.propertyList(
                from: record.payload, options: [], format: nil) as? [String: Any],
            let identifier = (plist["identifier"] as? String) ?? (plist["Identifier"] as? String),
            let publicKey = plist["public_key"] as? Data,
            let privateKey = plist["private_key"] as? Data,
            let signingKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: privateKey),
            signingKey.publicKey.rawRepresentation == publicKey
        else { throw RemotePairingPairVerifyError.invalidCredential }
        try self.init(
            hostIdentifier: identifier,
            hostPrivateKey: privateKey,
            peerIdentifier: peerIdentifier,
            peerPublicKey: peerPublicKey)
    }
}

public enum RemotePairingPairVerifyError: Error, LocalizedError, Equatable, Sendable {
    case invalidCredential
    case invalidState
    case malformedMessage
    case peerIdentityMismatch
    case invalidPeerSignature
    case peerRejected
    case cryptographicFailure
}

extension RemotePairingPairVerifyError {
    public var errorDescription: String? {
        switch self {
        case .invalidCredential: return "The saved RemotePairing host or peer credential is invalid."
        case .invalidState: return "The RemotePairing peer sent a message in an invalid protocol state."
        case .malformedMessage: return "The RemotePairing peer sent a malformed authentication message."
        case .peerIdentityMismatch: return "The live device identity does not match the identity approved during Pair-Setup."
        case .invalidPeerSignature: return "The live device could not prove possession of the approved Ed25519 identity key."
        case .peerRejected: return "The device explicitly rejected this pairing credential. Pair the device again in Settings."
        case .cryptographicFailure: return "The RemotePairing authentication exchange could not be completed securely."
        }
    }
}

/// Stable, secret-free failure codes crossing the Network Extension boundary.
/// The extension may terminate before the host app receives its Swift error
/// type, so the NSError domain/code pair preserves the actionable distinction.
public enum RemotePairingTransportFailure {
    public static let errorDomain = "app.kagistore.remote-pairing.transport"

    public enum Code: Int, Sendable {
        case pairingRejected = 4101
        case peerIdentityMismatch = 4102
        case peerAuthenticationFailed = 4103
        case protocolFailure = 4104
    }

    public static func bridge(_ error: Error) -> NSError {
        let code: Code
        if let pairVerify = error as? RemotePairingPairVerifyError {
            switch pairVerify {
            case .peerRejected: code = .pairingRejected
            case .peerIdentityMismatch: code = .peerIdentityMismatch
            case .invalidPeerSignature: code = .peerAuthenticationFailed
            default: code = .protocolFailure
            }
        } else {
            code = .protocolFailure
        }
        return NSError(
            domain: errorDomain,
            code: code.rawValue,
            userInfo: [NSLocalizedDescriptionKey: error.localizedDescription]
        )
    }

    public static func code(for error: Error) -> Code? {
        let value = error as NSError
        guard value.domain == errorDomain else { return nil }
        return Code(rawValue: value.code)
    }
}

/// Host-side Pair-Verify state machine for the RPPairing JSON/TLV8 profile.
/// It performs mutual Ed25519 identity proofs over ephemeral X25519, derives
/// the Pair-Verify AEAD key with HKDF-SHA512, and withholds the shared secret
/// until state 4 is acknowledged. It does not encrypt the TCP channel itself.
public final class RemotePairingPairVerifySession {
    public enum State: Equatable, Sendable {
        case idle
        case awaitingDeviceM2
        case awaitingDeviceM4
        case verified
        case failed
    }

    private enum TLV {
        static let identifier: UInt8 = 0x01
        static let publicKey: UInt8 = 0x03
        static let encryptedData: UInt8 = 0x05
        static let state: UInt8 = 0x06
        static let error: UInt8 = 0x07
        static let signature: UInt8 = 0x0A
    }

    private static let verifySalt = Data("Pair-Verify-Encrypt-Salt".utf8)
    private static let verifyInfo = Data("Pair-Verify-Encrypt-Info".utf8)

    private let credential: RemotePairingPairVerifyCredential
    private var ephemeralKey: Curve25519.KeyAgreement.PrivateKey?
    private var sharedSecret: Data?
    private var storedState: State = .idle

    public init(credential: RemotePairingPairVerifyCredential) {
        self.credential = credential
    }

    public var state: State { storedState }

    /// Available only after peer proof and successful state-4 acknowledgement.
    public var authenticatedSharedSecret: Data? {
        storedState == .verified ? sharedSecret : nil
    }

    /// Creates state 1 with a fresh ephemeral X25519 public key.
    public func begin() throws -> Data {
        guard storedState == .idle else { throw RemotePairingPairVerifyError.invalidState }
        let key = Curve25519.KeyAgreement.PrivateKey()
        ephemeralKey = key
        storedState = .awaitingDeviceM2
        return Data(
            TLV8.encode([
                TLV8.Item(type: TLV.state, value: [0x01]),
                TLV8.Item(type: TLV.publicKey, value: Array(key.publicKey.rawRepresentation)),
            ]))
    }

    /// Consumes device state 2 or state 4. Returns the host state-3 TLV when
    /// required; nil means state 4 completed successfully.
    public func receiveDeviceMessage(_ data: Data) throws -> Data? {
        do {
            let items = try TLV8.decode([UInt8](data))
            guard let rawState = TLV8.value(of: TLV.state, in: items), rawState.count == 1
            else { throw RemotePairingPairVerifyError.malformedMessage }
            if TLV8.value(of: TLV.error, in: items) != nil {
                throw RemotePairingPairVerifyError.peerRejected
            }
            switch (storedState, rawState[0]) {
            case (.awaitingDeviceM2, 0x02):
                return try makeState3(from: items)
            case (.awaitingDeviceM4, 0x04):
                storedState = .verified
                ephemeralKey = nil
                return nil
            default:
                throw RemotePairingPairVerifyError.invalidState
            }
        } catch {
            invalidate()
            if let typed = error as? RemotePairingPairVerifyError { throw typed }
            throw RemotePairingPairVerifyError.malformedMessage
        }
    }

    private func makeState3(from items: [TLV8.Item]) throws -> Data {
        guard let ephemeralKey,
            let rawPeerEphemeral = TLV8.value(of: TLV.publicKey, in: items),
            rawPeerEphemeral.count == 32,
            let encryptedPeerProof = TLV8.value(of: TLV.encryptedData, in: items),
            encryptedPeerProof.count >= 16,
            let peerEphemeral = try? Curve25519.KeyAgreement.PublicKey(
                rawRepresentation: Data(rawPeerEphemeral))
        else { throw RemotePairingPairVerifyError.malformedMessage }

        let secret: Data
        let key: SymmetricKey
        do {
            let shared = try ephemeralKey.sharedSecretFromKeyAgreement(with: peerEphemeral)
            secret = shared.withUnsafeBytes { Data($0) }
            key = shared.hkdfDerivedSymmetricKey(
                using: SHA512.self,
                salt: Self.verifySalt,
                sharedInfo: Self.verifyInfo,
                outputByteCount: 32)
        } catch {
            throw RemotePairingPairVerifyError.cryptographicFailure
        }

        let peerProof = try Self.open(encryptedPeerProof, key: key, nonceLabel: "PV-Msg02")
        let proofItems: [TLV8.Item]
        do { proofItems = try TLV8.decode([UInt8](peerProof)) } catch { throw RemotePairingPairVerifyError.malformedMessage }

        guard let identifierBytes = TLV8.value(of: TLV.identifier, in: proofItems),
            let identifier = String(bytes: identifierBytes, encoding: .utf8),
            identifier == credential.peerIdentifier
        else { throw RemotePairingPairVerifyError.peerIdentityMismatch }
        guard let signature = TLV8.value(of: TLV.signature, in: proofItems),
            signature.count == 64
        else { throw RemotePairingPairVerifyError.malformedMessage }

        let hostEphemeralPublic = Data(ephemeralKey.publicKey.rawRepresentation)
        let peerEphemeralPublic = Data(rawPeerEphemeral)
        let peerTranscript =
            peerEphemeralPublic
            + Data(credential.peerIdentifier.utf8)
            + hostEphemeralPublic
        guard credential.peerSigningKey.isValidSignature(Data(signature), for: peerTranscript)
        else { throw RemotePairingPairVerifyError.invalidPeerSignature }

        let hostTranscript =
            hostEphemeralPublic
            + Data(credential.hostIdentifier.utf8)
            + peerEphemeralPublic
        let hostSignature: Data
        do { hostSignature = try credential.hostSigningKey.signature(for: hostTranscript) } catch {
            throw RemotePairingPairVerifyError.cryptographicFailure
        }

        let hostProof = Data(
            TLV8.encode([
                TLV8.Item(type: TLV.identifier, string: credential.hostIdentifier),
                TLV8.Item(type: TLV.signature, value: Array(hostSignature)),
            ]))
        let encryptedHostProof = try Self.seal(hostProof, key: key, nonceLabel: "PV-Msg03")
        sharedSecret = secret
        storedState = .awaitingDeviceM4
        return Data(
            TLV8.encode([
                TLV8.Item(type: TLV.state, value: [0x03]),
                TLV8.Item(type: TLV.encryptedData, value: Array(encryptedHostProof)),
            ]))
    }

    private func invalidate() {
        storedState = .failed
        ephemeralKey = nil
        sharedSecret = nil
    }

    private static func nonce(_ label: String) throws -> ChaChaPoly.Nonce {
        let bytes = Data([0, 0, 0, 0]) + Data(label.utf8)
        guard bytes.count == 12 else {
            throw RemotePairingPairVerifyError.cryptographicFailure
        }
        return try ChaChaPoly.Nonce(data: bytes)
    }

    private static func open(
        _ combinedCiphertext: [UInt8], key: SymmetricKey, nonceLabel: String
    ) throws -> Data {
        guard combinedCiphertext.count >= 16 else {
            throw RemotePairingPairVerifyError.malformedMessage
        }
        do {
            let bytes = Data(combinedCiphertext)
            let box = try ChaChaPoly.SealedBox(
                nonce: nonce(nonceLabel),
                ciphertext: Data(bytes.dropLast(16)),
                tag: Data(bytes.suffix(16)))
            return try ChaChaPoly.open(box, using: key)
        } catch let error as RemotePairingPairVerifyError {
            throw error
        } catch {
            throw RemotePairingPairVerifyError.cryptographicFailure
        }
    }

    private static func seal(
        _ plaintext: Data, key: SymmetricKey, nonceLabel: String
    ) throws -> Data {
        do {
            let box = try ChaChaPoly.seal(plaintext, using: key, nonce: nonce(nonceLabel))
            return box.ciphertext + box.tag
        } catch {
            throw RemotePairingPairVerifyError.cryptographicFailure
        }
    }
}
