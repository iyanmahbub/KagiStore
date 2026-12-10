// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftData
import SwiftUI

extension AppleIDSignInSheet {
    private struct PersistableAccount {
        let credentials: AppleIDDeveloperCredentials
        let storedAccount: StoredAppleIDAccount
        let isNewAccount: Bool
    }

    @MainActor
    func signIn() async {
        isSigningIn = true
        currentStep = 2
        errorMessage = nil
        defer { isSigningIn = false }
        guard let serverURL = anisetteServerURLFromInput() else {
            currentStep = 1
            errorMessage = "Enter an HTTPS Anisette server URL with a valid host and no query or fragment."
            return
        }
        let existingRecord = await AnisetteRecordVault.load(serverURL: serverURL, vault: container.vault)
        do {
            let (credentials, updatedRecord) = try await container.appleIDSigner.authenticateAndPrepareIdentity(
                appleIDEmail: email,
                password: password,
                deviceUDID: deviceUDID,
                deviceName: developerDeviceName,
                anisetteServerURL: serverURL,
                existingAnisetteRecord: existingRecord,
                requestTimeout: container.anisetteRequestTimeout
            ) { sentViaSMS in
                await requestTwoFactorCode(sentViaSMS: sentViaSMS)
            }
            let account = try await persistCredentialSession(
                credentials,
                updatedRecord: updatedRecord,
                serverURL: serverURL
            )
            signedInTeamName = account.teamName
            signedInTeamIdentifier = account.teamIdentifier
            currentStep = 3
        } catch {
            currentStep = 1
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func persistCredentialSession(
        _ credentials: AppleIDDeveloperCredentials,
        updatedRecord: AnisetteProvisioningRecord,
        serverURL: URL
    ) async throws -> StoredAppleIDAccount {
        try await AnisetteRecordVault.save(updatedRecord, serverURL: serverURL, vault: container.vault)
        let account = makePersistableAccount(credentials)
        let encoded = try JSONEncoder().encode(account.credentials)
        try await container.vault.save(encoded, for: CertificateVaultKeys.appleIDCredentials(account.storedAccount.id))
        if account.isNewAccount { modelContext.insert(account.storedAccount) }
        try modelContext.save()
        return account.storedAccount
    }

    @MainActor
    private func makePersistableAccount(
        _ credentials: AppleIDDeveloperCredentials
    ) -> PersistableAccount {
        var persistedCredentials = credentials
        let summary = credentials.summary
        let existingAccount = appleIDAccounts.first {
            $0.appleIDEmail.caseInsensitiveCompare(summary.appleIDEmail) == .orderedSame
                && $0.teamIdentifier == summary.teamIdentifier
        }
        let accountID = existingAccount?.id ?? summary.id
        persistedCredentials.summary.id = accountID
        guard let existingAccount else {
            let newAccount = StoredAppleIDAccount(
                id: accountID,
                appleIDEmail: summary.appleIDEmail,
                teamIdentifier: summary.teamIdentifier,
                teamName: summary.teamName,
                certificateSerialNumber: summary.certificateSerialNumber,
                expirationDate: summary.expirationDate,
                registeredAppIDCount: summary.registeredAppIDCount,
                maxWeeklyAppIDs: summary.maxWeeklyAppIDs,
                anisetteServerURL: summary.anisetteServerURL
            )
            return PersistableAccount(
                credentials: persistedCredentials,
                storedAccount: newAccount,
                isNewAccount: true
            )
        }
        existingAccount.appleIDEmail = summary.appleIDEmail
        existingAccount.teamIdentifier = summary.teamIdentifier
        existingAccount.teamName = summary.teamName
        existingAccount.certificateSerialNumber = summary.certificateSerialNumber
        existingAccount.expirationDate = summary.expirationDate
        existingAccount.registeredAppIDCount = summary.registeredAppIDCount
        existingAccount.maxWeeklyAppIDs = summary.maxWeeklyAppIDs
        existingAccount.anisetteServerURL = summary.anisetteServerURL
        existingAccount.updatedAt = .now
        return PersistableAccount(
            credentials: persistedCredentials,
            storedAccount: existingAccount,
            isNewAccount: false
        )
    }

    @MainActor
    func checkServerHealth() async {
        guard !isCheckingServer else { return }
        isCheckingServer = true
        serverHealth = nil
        serverHealthError = nil
        defer { isCheckingServer = false }

        guard let serverURL = anisetteServerURLFromInput() else {
            serverHealthError = "Enter an HTTPS Anisette server URL with a valid host and no query or fragment."
            return
        }
        let existingRecord = await AnisetteRecordVault.load(
            serverURL: serverURL,
            vault: container.vault
        )
        do {
            let result = try await container.appleIDSigner.checkAnisetteServer(
                serverURL: serverURL,
                existingRecord: existingRecord,
                requestTimeout: container.anisetteRequestTimeout
            )
            try await AnisetteRecordVault.save(
                result.updatedRecord,
                serverURL: serverURL,
                vault: container.vault
            )
            serverHealth = result.health
        } catch {
            serverHealthError = error.localizedDescription
        }
    }

    func applyPastedUDID(_ values: [String]) {
        guard let value = values.first,
              let normalizedUDID = UDIDMatcher.normalizeUDID(value),
              UDIDMatcher.isSupportedUDID(normalizedUDID) else {
            errorMessage = "Paste a modern 24-character or legacy 40-character UDID "
                + "copied from Finder or Apple Configurator."
            return
        }
        deviceUDID = normalizedUDID
        errorMessage = nil
    }

    func anisetteServerTitle(at index: Int) -> String {
        switch index {
        case 0: "Primary Server (Default)"
        case 1: "Secondary Server (macOS)"
        case 2: "Tertiary Server"
        default: "Server \(index + 1)"
        }
    }

    func anisetteServerTitle(for server: String) -> String {
        guard let index = AnisetteServerCatalog.serverURLStrings.firstIndex(of: server) else {
            return "Custom Server"
        }
        return anisetteServerTitle(at: index)
    }

    private func anisetteServerURLFromInput() -> URL? {
        let value = anisetteURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            return nil
        }
        return url
    }

    @MainActor
    private func requestTwoFactorCode(sentViaSMS: Bool) async -> String? {
        twoFactorSentViaSMS = sentViaSMS
        twoFactorCode = ""
        awaiting2FA = true
        return await withCheckedContinuation { continuation in
            twoFactorContinuation = continuation
        }
    }
}
