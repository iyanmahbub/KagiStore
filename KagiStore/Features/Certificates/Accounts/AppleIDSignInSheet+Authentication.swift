// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

extension AppleIDSignInSheet {
    private struct ServerAuthenticationResult {
        let credentials: AppleIDDeveloperCredentials
        let updatedRecord: AnisetteProvisioningRecord
        let serverURL: URL
    }

    private struct PersistableAccount {
        let credentials: AppleIDDeveloperCredentials
        let storedAccount: StoredAppleIDAccount
        let isNewAccount: Bool
    }

    @MainActor
    func signIn() async {
        guard !isSigningIn else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        focusedField = nil
        isSigningIn = true
        signInStage = "Connecting securely to Apple…"
        withAnimation(.snappy) { currentStep = 2 }
        errorMessage = nil
        defer { isSigningIn = false }
        guard UDIDMatcher.isSupportedUDID(deviceUDID) else {
            currentStep = 1
            errorMessage = "Import a trusted pairing record or paste a UDID before connecting the team."
            return
        }
        guard let serverURL = anisetteServerURLFromInput() else {
            currentStep = 1
            errorMessage = "Enter an HTTPS Anisette server URL with a valid host and no query or fragment."
            return
        }
        do {
            signInStage = "Verifying Apple ID and device…"
            let result = try await authenticateWithServerFailover(preferredURL: serverURL)
            signInStage = "Preparing your developer certificate…"
            anisetteURLString = result.serverURL.absoluteString
            let account = try await persistCredentialSession(
                result.credentials,
                updatedRecord: result.updatedRecord,
                serverURL: result.serverURL
            )
            signedInTeamName = account.teamName
            signedInTeamIdentifier = account.teamIdentifier
            withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) { currentStep = 3 }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            withAnimation(.snappy) { currentStep = 1 }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    func preparePKCS12Export() async {
        guard let account = appleIDAccounts.first(where: {
            $0.teamIdentifier == signedInTeamIdentifier
        }),
        let stored = try? await container.vault.data(for: CertificateVaultKeys.appleIDCredentials(account.id)),
        let credentials = try? JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: stored) else {
            errorMessage = "The signing certificate could not be loaded from Keychain."
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }
        exportedP12Document = ExportedPKCS12Document(data: credentials.p12Data)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    @MainActor
    private func authenticateWithServerFailover(
        preferredURL: URL
    ) async throws -> ServerAuthenticationResult {
        var candidates = [preferredURL]
        for value in AnisetteServerCatalog.serverURLStrings {
            guard let candidate = URL(string: value), !candidates.contains(candidate) else { continue }
            candidates.append(candidate)
        }
        var lastError: (any Error)?
        for (index, candidate) in candidates.enumerated() {
            let record = await AnisetteRecordVault.load(serverURL: candidate, vault: container.vault)
            do {
                let (credentials, updatedRecord) = try await container.appleIDSigner.authenticateAndPrepareIdentity(
                    appleIDEmail: email,
                    password: password,
                    deviceUDID: deviceUDID,
                    deviceName: developerDeviceName,
                    anisetteServerURL: candidate,
                    existingAnisetteRecord: record,
                    requestTimeout: container.anisetteRequestTimeout,
                    progressHandler: { stage in
                        signInStage = stage.message
                    }
                ) { sentViaSMS, previousError in
                    await requestTwoFactorCode(sentViaSMS: sentViaSMS, previousError: previousError)
                }
                return ServerAuthenticationResult(
                    credentials: credentials,
                    updatedRecord: updatedRecord,
                    serverURL: candidate
                )
            } catch {
                lastError = error
                guard index + 1 < candidates.count, isRetryableServerRejection(error) else { throw error }
            }
        }
        throw lastError ?? KagiError.unavailable("No configured Anisette server could authenticate the account.")
    }

    private func isRetryableServerRejection(_ error: any Error) -> Bool {
        if let authenticationError = error as? AppleIDAuthenticationError {
            return authenticationError.shouldFailoverAnisetteServer
        }
        if let anisetteError = error as? AnisetteGenerator.GenerationError,
           case .serverRejected = anisetteError {
            return true
        }
        return false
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
    func startUDIDEnrollment() async {
        guard udidEnrollmentServer == nil else { return }
        errorMessage = nil
        udidEnrollmentMessage = "Starting a temporary device-enrollment server…"
        let server = UDIDEnrollmentServer { udid in
            NotificationCenter.default.post(name: .udidEnrollmentCompleted, object: udid)
        }
        do {
            let profileURL = try await server.start()
            udidEnrollmentServer = server
            let backgroundTask = UDIDEnrollmentBackgroundTask()
            let identifier = UIApplication.shared.beginBackgroundTask(withName: "UDID profile enrollment") {
                server.stop()
                let expiredIdentifier = backgroundTask.take()
                guard expiredIdentifier != .invalid else { return }
                Task { @MainActor in
                    UIApplication.shared.endBackgroundTask(expiredIdentifier)
                }
            }
            backgroundTask.set(identifier)
            udidEnrollmentBackgroundTask = backgroundTask
            let opened = await UIApplication.shared.open(profileURL, options: [:])
            guard opened else {
                stopUDIDEnrollment()
                throw KagiError.unavailable("Safari could not open the local enrollment profile.")
            }
            udidEnrollmentMessage = "In Settings, tap Profile Downloaded, then Install to share this device's UDID."
        } catch {
            server.stop()
            stopUDIDEnrollment()
            udidEnrollmentMessage = nil
            errorMessage = "Could not start automatic UDID enrollment: \(error.localizedDescription)"
        }
    }

    @MainActor
    func stopUDIDEnrollment() {
        udidEnrollmentServer?.stop()
        udidEnrollmentServer = nil
        guard let backgroundTask = udidEnrollmentBackgroundTask else { return }
        udidEnrollmentBackgroundTask = nil
        let identifier = backgroundTask.take()
        if identifier != .invalid {
            UIApplication.shared.endBackgroundTask(identifier)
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

    private func anisetteServerURLFromInput() -> URL? {
        if anisetteServerSelection != "custom" {
            return AnisetteServerCatalog.resolvedURL(forSelection: anisetteServerSelection)
        }
        AnisetteServerCatalog.validatedServerURL(anisetteURLString)
    }

    @MainActor
    private func requestTwoFactorCode(
        sentViaSMS: Bool,
        previousError: String?
    ) async -> AppleIDVerificationAction {
        twoFactorCode = ""
        signInStage = sentViaSMS ? "Waiting for SMS verification…" : "Waiting for trusted-device verification…"
        twoFactorPromptMessage = previousError ?? (sentViaSMS
            ? "Enter the 6-digit code sent by SMS."
            : "Enter the 6-digit code shown on your trusted device.")
        awaiting2FA = true
        return await withCheckedContinuation { continuation in
            twoFactorContinuation = continuation
        }
    }
}
