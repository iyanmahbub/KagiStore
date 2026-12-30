//
//  RemotePairingSharedCredentialStore.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Explicitly stages one selected RemotePairing identity and its independently
/// confirmed peer pin for the Packet Tunnel extension. Secrets remain in the
/// device-only Keychain; only opaque identifiers cross the provider message.
public final class RemotePairingSharedCredentialStore: Sendable {
    public enum StoreError: Error, Equatable, Sendable {
        case sharedAccessGroupUnavailable
        case invalidPairingRecord
        case credentialTooLarge
        case incompleteCredentialSet
    }

    public static let service = "app.kagistore.remote-pairing.shared"
    public static let accessGroupInfoKey = "KagiSharedKeychainAccessGroup"
    private let vault: any CredentialVault

    public init(vault: (any CredentialVault)? = nil) throws {
        if let vault {
            self.vault = vault
        } else {
            guard let group = Bundle.main.object(
                forInfoDictionaryKey: Self.accessGroupInfoKey
            ) as? String, !group.isEmpty else {
                throw StoreError.sharedAccessGroupUnavailable
            }
            self.vault = KeychainVault(service: Self.service, accessGroup: group)
        }
    }

    public func stage(
        pairingRecord: PairingRecord,
        trustPin: RemotePairingPeerTrustPin
    ) throws {
        guard pairingRecord.format == .remotePairing,
            pairingRecord.identityKind == .deviceIdentifier,
            pairingRecord.deviceUDID.caseInsensitiveCompare(trustPin.deviceUDID) == .orderedSame
        else { throw StoreError.invalidPairingRecord }
        try trustPin.validate()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let recordData = try encoder.encode(pairingRecord)
        let pinData = try encoder.encode(trustPin)
        guard recordData.count <= PairingRecord.maximumImportSize + 32_768,
            pinData.count <= 16_384
        else { throw StoreError.credentialTooLarge }

        let recordKey = Self.recordKey(for: pairingRecord.deviceUDID)
        let pinKey = Self.pinKey(for: pairingRecord.deviceUDID)
        do {
            try vault.store(recordData, forKey: recordKey)
            try vault.store(pinData, forKey: pinKey)
        } catch {
            try? vault.delete(forKey: recordKey)
            try? vault.delete(forKey: pinKey)
            throw error
        }
    }

    public func loadPairingRecord(deviceUDID: String) throws -> PairingRecord {
        let data = try vault.read(forKey: Self.recordKey(for: deviceUDID))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard let record = try? decoder.decode(PairingRecord.self, from: data),
            record.deviceUDID.caseInsensitiveCompare(deviceUDID) == .orderedSame,
            record.format == .remotePairing,
            record.identityKind == .deviceIdentifier
        else { throw StoreError.incompleteCredentialSet }
        return record
    }

    public func loadTrustPin(deviceUDID: String) throws -> RemotePairingPeerTrustPin {
        let data = try vault.read(forKey: Self.pinKey(for: deviceUDID))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard let pin = try? decoder.decode(RemotePairingPeerTrustPin.self, from: data),
            pin.deviceUDID.caseInsensitiveCompare(deviceUDID) == .orderedSame
        else { throw StoreError.incompleteCredentialSet }
        try pin.validate()
        return pin
    }

    public func remove(deviceUDID: String) throws {
        try vault.delete(forKey: Self.recordKey(for: deviceUDID))
        try vault.delete(forKey: Self.pinKey(for: deviceUDID))
    }

    public func trustStore() -> RemotePairingPeerTrustStore {
        RemotePairingPeerTrustStore(vault: vault)
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func recordKey(for deviceUDID: String) -> String {
        "remote-pairing.record.\(digest(deviceUDID))"
    }

    private static func pinKey(for deviceUDID: String) -> String {
        "remote-pairing.pin.\(digest(deviceUDID))"
    }
}
