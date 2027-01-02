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
/// device-only shared Keychain group; provider preferences carry only bounded,
/// non-secret device identity and Bonjour locator metadata.
public final class RemotePairingSharedCredentialStore: Sendable {
    public enum StoreError: Error, Equatable, Sendable {
        case sharedAccessGroupUnavailable
        case invalidPairingRecord
        case credentialTooLarge
        case incompleteCredentialSet
        case rollbackFailed
    }

    public static let service = "app.kagistore.remote-pairing.shared"
    public static let accessGroupInfoKey = "KagiSharedKeychainAccessGroup"
    private let vault: any CredentialVault

    public init(vault: (any CredentialVault)? = nil) throws {
        if let vault {
            self.vault = vault
        } else {
            guard
                let group = Bundle.main.object(
                    forInfoDictionaryKey: Self.accessGroupInfoKey
                ) as? String, !group.isEmpty
            else {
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
            pairingRecord.deviceUDID.caseInsensitiveCompare(trustPin.deviceUDID) == .orderedSame,
            pairingRecord.remotePairingPeerIdentifier.map({ $0 == trustPin.peerIdentifier }) ?? true,
            pairingRecord.remotePairingPeerPublicKey.map({ $0 == trustPin.publicKey }) ?? true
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
        let trustStore = RemotePairingPeerTrustStore(vault: vault)
        // Preserve the prior credential pair before changing either Keychain
        // item. A failed second write must not silently erase a working pin.
        let previousRecord = try Self.readIfPresent(recordKey, from: vault)
        let previousPin: RemotePairingPeerTrustPin?
        do {
            previousPin = try trustStore.load(deviceUDID: pairingRecord.deviceUDID)
        } catch VaultError.notFound {
            previousPin = nil
        }

        do {
            try vault.store(recordData, forKey: recordKey)
            try trustStore.save(trustPin)
        } catch {
            let originalError = error
            do {
                if let previousRecord {
                    try vault.store(previousRecord, forKey: recordKey)
                } else {
                    try vault.delete(forKey: recordKey)
                }
                if let previousPin {
                    try trustStore.save(previousPin)
                } else {
                    try trustStore.remove(deviceUDID: pairingRecord.deviceUDID)
                }
            } catch {
                throw StoreError.rollbackFailed
            }
            throw originalError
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
        do {
            return try RemotePairingPeerTrustStore(vault: vault).load(deviceUDID: deviceUDID)
        } catch {
            throw StoreError.incompleteCredentialSet
        }
    }

    public func removeTrustPin(deviceUDID: String) throws {
        try RemotePairingPeerTrustStore(vault: vault).remove(deviceUDID: deviceUDID)
    }

    public func remove(deviceUDID: String) throws {
        let recordKey = Self.recordKey(for: deviceUDID)
        let trustStore = RemotePairingPeerTrustStore(vault: vault)
        let previousRecord = try Self.readIfPresent(recordKey, from: vault)
        let previousPin: RemotePairingPeerTrustPin?
        do {
            previousPin = try trustStore.load(deviceUDID: deviceUDID)
        } catch VaultError.notFound {
            previousPin = nil
        }

        do {
            try vault.delete(forKey: recordKey)
            try trustStore.remove(deviceUDID: deviceUDID)
        } catch {
            let originalError = error
            do {
                if let previousRecord {
                    try vault.store(previousRecord, forKey: recordKey)
                }
                if let previousPin {
                    try trustStore.save(previousPin)
                }
            } catch {
                throw StoreError.rollbackFailed
            }
            throw originalError
        }
    }

    public func trustStore() -> RemotePairingPeerTrustStore {
        RemotePairingPeerTrustStore(vault: vault)
    }

    private static func readIfPresent(
        _ key: String,
        from vault: any CredentialVault
    ) throws -> Data? {
        do {
            return try vault.read(forKey: key)
        } catch VaultError.notFound {
            return nil
        }
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func recordKey(for deviceUDID: String) -> String {
        "remote-pairing.record.\(digest(deviceUDID))"
    }

}
