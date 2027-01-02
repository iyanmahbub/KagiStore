//
//  RemotePairingPeerTrustPin.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// A peer Ed25519 key explicitly approved by the user after comparing its
/// full fingerprint through an independent trusted channel. An advertisement,
/// UDID, Bonjour name, or imported host identity is never sufficient approval.
public struct RemotePairingPeerTrustPin: Codable, Equatable, Sendable {
    public let deviceUDID: String
    public let peerIdentifier: String
    public let publicKey: Data
    public let fingerprint: String
    public let confirmedAt: Date

    private init(
        deviceUDID: String,
        peerIdentifier: String,
        publicKey: Data,
        fingerprint: String,
        confirmedAt: Date
    ) {
        self.deviceUDID = deviceUDID
        self.peerIdentifier = peerIdentifier
        self.publicKey = publicKey
        self.fingerprint = fingerprint
        self.confirmedAt = confirmedAt
    }

    public enum TrustError: Error, Equatable, Sendable {
        case invalidIdentity
        case invalidPublicKey
        case fingerprintMismatch
        case corruptStoredPin
        case recordIdentityMismatch
    }

    /// The exact SHA-256 fingerprint the user must compare and type.
    public static func fingerprint(for publicKey: Data) throws -> String {
        guard publicKey.count == 32,
            (try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey)) != nil
        else { throw TrustError.invalidPublicKey }
        return SHA256.hash(publicKey)
            .map { String(format: "%02X", $0) }
            .joined()
    }

    /// Creates a trust pin only after the user types the complete displayed
    /// fingerprint. Callers must display the fingerprint over an independent
    /// channel; this function does not claim the channel itself is trusted.
    public static func confirm(
        deviceUDID: String,
        peerIdentifier: String,
        publicKey: Data,
        typedFingerprint: String,
        now: Date = Date()
    ) throws -> Self {
        let device = deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        let peer = peerIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !device.isEmpty, device.utf8.count <= 160,
            !peer.isEmpty, peer.utf8.count <= 160,
            device == deviceUDID, peer == peerIdentifier,
            !device.contains("\0"), !peer.contains("\0")
        else { throw TrustError.invalidIdentity }
        let expected = try fingerprint(for: publicKey)
        let supplied =
            typedFingerprint
            .filter { !$0.isWhitespace && $0 != "-" }
            .uppercased()
        guard supplied == expected else { throw TrustError.fingerprintMismatch }
        return Self(
            deviceUDID: device,
            peerIdentifier: peer,
            publicKey: publicKey,
            fingerprint: expected,
            confirmedAt: now
        )
    }

    /// Creates a trust pin from a peer identity authenticated by the
    /// completed Pair-Setup SRP exchange and verified Ed25519 M5 signature.
    /// The proof token can only be constructed by the Pair-Setup session.
    public static func confirm(
        after proof: RemotePairingPairSetupPeerProof,
        now: Date = Date()
    ) throws -> Self {
        let pin = try Self(
            deviceUDID: proof.deviceUDID,
            peerIdentifier: proof.peerIdentifier,
            publicKey: proof.publicKey,
            fingerprint: fingerprint(for: proof.publicKey),
            confirmedAt: now)
        try pin.validate()
        return pin
    }

    /// Rechecks serialized key material before it is used for Pair-Verify.
    public func validate() throws {
        let normalizedDeviceUDID = deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPeerIdentifier = peerIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let containsControlCharacters =
            deviceUDID.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            || peerIdentifier.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        let expectedFingerprint = try? Self.fingerprint(for: publicKey)
        guard !normalizedDeviceUDID.isEmpty, normalizedDeviceUDID == deviceUDID,
            deviceUDID.utf8.count <= 160,
            !normalizedPeerIdentifier.isEmpty, normalizedPeerIdentifier == peerIdentifier,
            peerIdentifier.utf8.count <= 160,
            !containsControlCharacters,
            let expectedFingerprint, fingerprint == expectedFingerprint
        else { throw TrustError.corruptStoredPin }
    }
}

/// Device-only Keychain storage for user-confirmed RemotePairing peer keys.
/// The existing CredentialVault keeps the pin out of ordinary preferences/files.
public final class RemotePairingPeerTrustStore: Sendable {
    private let vault: any CredentialVault
    private let namespace: String

    public init(
        vault: any CredentialVault = KeychainVault(),
        namespace: String = "app.kagistore.remote-pairing.peer-trust"
    ) {
        self.vault = vault
        self.namespace = namespace
    }

    public func save(_ pin: RemotePairingPeerTrustPin) throws {
        try pin.validate()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try vault.store(encoder.encode(pin), forKey: storageKey(for: pin.deviceUDID))
    }

    public func load(deviceUDID: String) throws -> RemotePairingPeerTrustPin {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let data = try vault.read(forKey: storageKey(for: deviceUDID))
        guard let pin = try? decoder.decode(RemotePairingPeerTrustPin.self, from: data),
            pin.deviceUDID == deviceUDID
        else { throw RemotePairingPeerTrustPin.TrustError.corruptStoredPin }
        try pin.validate()
        return pin
    }

    public func remove(deviceUDID: String) throws {
        try vault.delete(forKey: storageKey(for: deviceUDID))
    }

    /// Loads the approved peer key and builds the exact Pair-Verify credential
    /// for this host pairing record. No key is inferred from discovery metadata.
    public func credential(
        for record: PairingRecord
    ) throws -> RemotePairingPairVerifyCredential {
        guard record.identityKind == .deviceIdentifier else {
            throw RemotePairingPeerTrustPin.TrustError.recordIdentityMismatch
        }
        let pin = try load(deviceUDID: record.deviceUDID)
        return try RemotePairingPairVerifyCredential(record: record, trustedPeer: pin)
    }

    private func storageKey(for deviceUDID: String) -> String {
        let digest = SHA256.hash(Data(deviceUDID.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(namespace).\(digest)"
    }
}

public extension RemotePairingPairVerifyCredential {
    /// Uses the host signing identity from the imported pairing record and the
    /// peer key from a separately user-confirmed Keychain trust pin.
    init(record: PairingRecord, trustedPeer: RemotePairingPeerTrustPin) throws {
        try trustedPeer.validate()
        guard record.format == .remotePairing,
            record.identityKind == .deviceIdentifier,
            record.deviceUDID.caseInsensitiveCompare(trustedPeer.deviceUDID) == .orderedSame,
            record.remotePairingPeerIdentifier.map({ $0 == trustedPeer.peerIdentifier }) ?? true,
            record.remotePairingPeerPublicKey.map({ $0 == trustedPeer.publicKey }) ?? true
        else { throw RemotePairingPeerTrustPin.TrustError.recordIdentityMismatch }
        try self.init(
            record: record,
            peerIdentifier: trustedPeer.peerIdentifier,
            peerPublicKey: trustedPeer.publicKey
        )
    }
}
