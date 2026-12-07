// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import Storage

/// URL-scoped Anisette persistence with a one-time migration from the former host-only key.
enum AnisetteRecordVault {
    static func load(serverURL: URL, vault: KeychainVault) async -> AnisetteProvisioningRecord? {
        let keys = [
            CertificateVaultKeys.anisetteRecord(serverURL),
            CertificateVaultKeys.legacyAnisetteRecord(serverURL)
        ]
        for key in keys {
            guard let data = try? await vault.data(for: key),
                  let record = try? JSONDecoder().decode(AnisetteProvisioningRecord.self, from: data) else {
                continue
            }
            return record
        }
        return nil
    }

    static func save(
        _ record: AnisetteProvisioningRecord,
        serverURL: URL,
        vault: KeychainVault
    ) async throws {
        let data = try JSONEncoder().encode(record)
        try await vault.save(data, for: CertificateVaultKeys.anisetteRecord(serverURL))
    }
}
