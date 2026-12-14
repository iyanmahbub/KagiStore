// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftData

/// Updates one persisted Apple ID team's live App ID quota after sign-in or signing.
@MainActor
enum AppleIDUsageRefresher {
    static func refresh(
        account: StoredAppleIDAccount,
        container: AppContainer,
        modelContext: ModelContext
    ) async throws -> AppleIDAccountUsage {
        guard let credentialsData = try await container.vault.data(
            for: CertificateVaultKeys.appleIDCredentials(account.id)
        ) else {
            throw KagiError.unavailable("The saved Apple ID session is missing from Keychain.")
        }
        let credentials = try JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: credentialsData)
        let existingRecord = await AnisetteRecordVault.load(
            serverURL: account.anisetteServerURL,
            vault: container.vault
        )
        let result = try await container.appleIDSigner.refreshAccountUsage(
            credentials: credentials,
            existingAnisetteRecord: existingRecord,
            requestTimeout: container.anisetteRequestTimeout
        )

        account.registeredAppIDCount = result.usage.registeredAppIDCount
        account.maxWeeklyAppIDs = result.usage.maximumWeeklyAppIDs
        account.appIDInventoryData = try JSONEncoder().encode(result.usage.appIDs)
        account.updatedAt = .now
        var updatedCredentials = credentials
        updatedCredentials.summary.registeredAppIDCount = result.usage.registeredAppIDCount
        updatedCredentials.summary.maxWeeklyAppIDs = result.usage.maximumWeeklyAppIDs
        try await container.vault.save(
            try JSONEncoder().encode(updatedCredentials),
            for: CertificateVaultKeys.appleIDCredentials(account.id)
        )
        try await AnisetteRecordVault.save(
            result.anisetteRecord,
            serverURL: account.anisetteServerURL,
            vault: container.vault
        )
        try modelContext.save()
        return result.usage
    }
}
