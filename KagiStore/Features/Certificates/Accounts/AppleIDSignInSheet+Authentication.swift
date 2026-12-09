// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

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
                anisetteServerURL: serverURL,
                existingAnisetteRecord: existingRecord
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
                existingRecord: existingRecord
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

    func detectUDIDFromClipboard() {
        guard let value = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              value.range(of: "^[0-9A-Fa-f]{40}$", options: .regularExpression) != nil else {
            errorMessage = "iOS does not expose the hardware UDID to apps. "
                + "Copy the 40-character value from Finder or Apple Configurator first."
            return
        }
        deviceUDID = value.uppercased()
        errorMessage = nil
    }

    func anisetteServerTitle(at index: Int) -> String {
        switch index {
        case 0: "iloader"
        case 1: "jkcoxson (Mac)"
        case 2: "SideStore (new)"
        default: "Anisette server \(index + 1)"
        }
    }

    func anisetteServerTitle(for server: String) -> String {
        guard let index = AnisetteServerCatalog.serverURLStrings.firstIndex(of: server) else {
            return "Custom Anisette server"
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
