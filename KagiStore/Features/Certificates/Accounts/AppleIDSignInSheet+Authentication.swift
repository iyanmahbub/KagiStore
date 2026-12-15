// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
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
        let resolvedUDID: String?
        let deviceListChecked: Bool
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
        signInStage = "Preparing secure device credentials…"
        withAnimation(reduceMotion ? .easeInOut(duration: 0.12) : .spring(response: 0.42, dampingFraction: 0.78)) {
            signInProgress.reset()
            currentStep = 2
        }
        errorMessage = nil
        cooldownUntil = nil
        defer { isSigningIn = false }
        guard let serverURL = anisetteServerURLFromInput() else {
            let message = "Enter an HTTPS Anisette URL or a private-LAN HTTP URL with a valid host and no query or fragment."
            errorMessage = message
            failSignInProgress(message)
            return
        }
        do {
            let localCertificateSerials = await locallyHeldCertificateSerialNumbers()
            let result = try await authenticateWithServerFailover(
                preferredURL: serverURL,
                locallyHeldCertificateSerialNumbers: localCertificateSerials
            )
            try await finishSignIn(using: result)
            anisetteURLString = result.serverURL.absoluteString
            applySignInProgress(.completed(.signingCertificateSetup))
            withAnimation(reduceMotion ? .easeInOut(duration: 0.12) : .spring(response: 0.42, dampingFraction: 0.78)) {
                currentStep = 3
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            let message = error.localizedDescription
            if let authenticationError = error as? AppleIDAuthenticationError,
               authenticationError.httpStatusCode == 503 {
                cooldownUntil = Date.now.addingTimeInterval(10 * 60)
            }
            failSignInProgress(message)
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = message
        }
    }

    @MainActor
    private func finishSignIn(using result: ServerAuthenticationResult) async throws {
        if let udid = result.resolvedUDID, UDIDMatcher.isSupportedUDID(udid) {
            deviceUDID = udid
            try await container.vault.save(Data(udid.utf8), for: CertificateVaultKeys.deviceUDID)
            UserDefaults.standard.set(udid, forKey: "deviceUDID")
            needsUDIDEnrollment = false
            deviceLookupUnavailable = false
        } else {
            needsUDIDEnrollment = result.deviceListChecked
            deviceLookupUnavailable = !result.deviceListChecked
        }
        let account = try await persistCredentialSession(
            result.credentials,
            updatedRecord: result.updatedRecord,
            serverURL: result.serverURL
        )
        signedInTeamName = account.teamName
        signedInTeamIdentifier = account.teamIdentifier
    }

    @MainActor
    func locallyHeldCertificateSerialNumbers() async -> Set<String> {
        var serialNumbers = Set<String>()
        for account in appleIDAccounts {
            guard let data = try? await container.vault.data(
                for: CertificateVaultKeys.appleIDCredentials(account.id)
            ), let credentials = try? JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: data),
               AppleIDPrivateKeyValidation.hasMatchingPrivateKey(
                   p12Data: credentials.p12Data,
                   password: credentials.p12Password,
                   certificateSerialNumber: credentials.summary.certificateSerialNumber
               ) else {
                continue
            }
            serialNumbers.insert(credentials.summary.certificateSerialNumber)
        }
        return serialNumbers
    }

    @MainActor
    private func anisetteServerCandidates(preferredURL: URL) async -> [URL] {
        let savedEndpoints = UserDefaults.standard.string(forKey: "anisetteSavedServerURLs")?
            .split(whereSeparator: \.isNewline)
            .compactMap { AnisetteServerCatalog.canonicalServerURL(String($0)) } ?? []
        return await AnisetteGenerator().rankedServerCandidates(
            forSelection: "auto",
            additionalEndpoints: savedEndpoints + [preferredURL]
        )
    }

    @MainActor
    private func authenticateWithServerFailover(
        preferredURL: URL,
        locallyHeldCertificateSerialNumbers: Set<String>
    ) async throws -> ServerAuthenticationResult {
        let candidates = await anisetteServerCandidates(preferredURL: preferredURL)
        guard !candidates.isEmpty else {
            throw KagiError.unavailable(
                "No healthy Anisette v3 server responded. Check the saved endpoints or network, then try again."
            )
        }
        let breaker = AnisetteServerCircuitBreaker.shared
        var lastError: (any Error)?
        var attemptedCandidate = false
        var latestCooldownDeadline: Date?
        for (index, candidate) in candidates.enumerated() {
            guard await breaker.canAttempt(candidate) else {
                let remaining = await breaker.cooldownRemaining(for: candidate)
                latestCooldownDeadline = max(latestCooldownDeadline ?? .distantPast, .now.addingTimeInterval(remaining))
                continue
            }
            attemptedCandidate = true
            applySignInProgress(.reset)
            let vault = container.vault
            let record = await AnisetteRecordVault.load(serverURL: candidate, vault: vault)
            do {
                let preparation = try await container.appleIDSigner.authenticateAndPrepareIdentity(
                    appleIDEmail: email,
                    password: password,
                    deviceUDID: deviceUDID,
                    deviceName: developerDeviceName,
                    currentDeviceModel: UIDevice.current.model,
                    anisetteServerURL: candidate,
                    existingAnisetteRecord: record,
                    requestTimeout: container.anisetteRequestTimeout,
                    automaticallyReplaceDevelopmentCertificate: replaceExistingCertificateAutomatically,
                    locallyHeldCertificateSerialNumbers: locallyHeldCertificateSerialNumbers,
                    progressHandler: { event in applySignInProgress(event) },
                    anisetteRecordHandler: { updatedRecord in
                        try await AnisetteRecordVault.save(updatedRecord, serverURL: candidate, vault: vault)
                    },
                    verificationCodeProvider: { sentViaSMS in
                        await requestTwoFactorCode(sentViaSMS: sentViaSMS)
                    }
                )
                await breaker.recordSuccess(for: candidate)
                await PairingLiveActivityController.shared.finish(status: .verified)
                return ServerAuthenticationResult(
                    credentials: preparation.credentials,
                    updatedRecord: preparation.anisetteRecord,
                    serverURL: candidate,
                    resolvedUDID: preparation.deviceUDID,
                    deviceListChecked: preparation.deviceListChecked
                )
            } catch {
                await breaker.recordFailure(error, for: candidate)
                lastError = error
                guard index + 1 < candidates.count, isRetryableServerRejection(error) else {
                    await PairingLiveActivityController.shared.finish(status: .failed)
                    throw error
                }
            }
        }
        if !attemptedCandidate {
            cooldownUntil = latestCooldownDeadline
            let seconds = max(0, Int((latestCooldownDeadline ?? .now).timeIntervalSinceNow.rounded(.up)))
            throw KagiError.unavailable(
                "Apple ID sign-in is paused. Try again in \(seconds / 60)m \(seconds % 60)s."
            )
        }
        throw lastError ?? KagiError.unavailable("No configured Anisette server could authenticate the account.")
    }

    private func isRetryableServerRejection(_ error: any Error) -> Bool {
        if AnisetteServerCircuitBreaker.isCircuitBreakingFailure(error) { return true }
        if let authenticationError = error as? AppleIDAuthenticationError {
            return authenticationError.shouldFailoverAnisetteServer
        }
        if let generationError = error as? AnisetteGenerator.GenerationError {
            return generationError == .machineHeadersMissing || generationError == .provisioningStateMissing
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
    private func requestTwoFactorCode(sentViaSMS: Bool) async -> String? {
        twoFactorSentViaSMS = sentViaSMS
        twoFactorCode = ""
        awaiting2FA = true
        let code = await withCheckedContinuation { continuation in
            twoFactorContinuation = continuation
        }
        if let code {
            await PairingLiveActivityController.shared.begin(code: code)
        }
        return code
    }
}
