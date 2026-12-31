//
//  AnisetteRecordVault.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// URL-scoped anisette persistence with a one-time load from the former
/// host-only key, so records saved before URL scoping keep working.
///
/// Every record travels through the credential vault: the identifier and
/// `adi_pb` blobs are machine identity and never touch plain files.
public enum AnisetteRecordVault {
    public static func load(
        serverURL: URL,
        vault: CredentialVault,
        allowLegacyHostFallback: Bool = true
    ) -> AnisetteProvisioningRecord? {
        let keys =
            allowLegacyHostFallback
            ? [
                CertificateVaultKeys.anisetteRecord(serverURL),
                CertificateVaultKeys.legacyAnisetteRecord(serverURL),
            ]
            : [CertificateVaultKeys.anisetteRecord(serverURL)]
        for key in keys {
            guard let data = try? vault.read(forKey: key),
                let record = try? JSONDecoder().decode(
                    AnisetteProvisioningRecord.self,
                    from: data)
            else {
                continue
            }
            if key != CertificateVaultKeys.anisetteRecord(serverURL) {
                try? vault.store(data, forKey: CertificateVaultKeys.anisetteRecord(serverURL))
            }
            return record
        }
        return nil
    }

    /// Forgets the stored machine identity for one endpoint.
    ///
    /// Used when Apple refuses a session: a stale provisioned record is one of
    /// the two reasons a `QH65B2` action comes back `1100`, so the retry starts
    /// from a freshly provisioned identity rather than replaying the old one.
    public static func clear(serverURL: URL, vault: CredentialVault) {
        try? vault.delete(forKey: CertificateVaultKeys.anisetteRecord(serverURL))
        try? vault.delete(forKey: CertificateVaultKeys.legacyAnisetteRecord(serverURL))
    }

    public static func save(
        _ record: AnisetteProvisioningRecord,
        serverURL: URL,
        vault: CredentialVault
    ) throws {
        let data = try JSONEncoder().encode(record)
        try vault.store(data, forKey: CertificateVaultKeys.anisetteRecord(serverURL))
    }
}
