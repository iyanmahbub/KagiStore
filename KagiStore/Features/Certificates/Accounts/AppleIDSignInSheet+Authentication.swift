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
        signInStage = "Connecting securely to Apple…"
        withAnimation(.snappy) { currentStep = 2 }
        errorMessage = nil
        defer { isSigningIn = false }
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
            if let udid = result.resolvedUDID,
               UDIDMatcher.isSupportedUDID(udid) {
                deviceUDID = udid
                try await container.vault.save(Data(udid.utf8), for: CertificateVaultKeys.deviceUDID)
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
            withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) { currentStep = 3 }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            withAnimation(.snappy) { currentStep = 1 }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    func startUDIDEnrollment() async {
        guard !isStartingUDIDEnrollment, udidEnrollmentServer == nil else { return }
        isStartingUDIDEnrollment = true
        enrollmentMessage = nil
        let vault = container.vault
        let holder = UDIDEnrollmentBackgroundTask()
        let server = UDIDEnrollmentServer { udid in
            try await vault.save(Data(udid.utf8), for: CertificateVaultKeys.deviceUDID)
            UserDefaults.standard.set(udid, forKey: "deviceUDID")
        }
        udidEnrollmentServer = server
        udidEnrollmentBackgroundTask = holder
        let backgroundID = UIApplication.shared.beginBackgroundTask(withName: "KagiStore UDID enrollment") {
            Task {
                await server.stop()
                let identifier = holder.take()
                guard identifier != .invalid else { return }
                await MainActor.run { UIApplication.shared.endBackgroundTask(identifier) }
            }
        }
        guard backgroundID != .invalid else {
            await server.stop()
            udidEnrollmentServer = nil
            udidEnrollmentBackgroundTask = nil
            isStartingUDIDEnrollment = false
            enrollmentMessage = "iOS could not reserve background time for UDID enrollment. "
                + "Keep KagiStore open and retry."
            return
        }
        holder.set(backgroundID)
        defer { isStartingUDIDEnrollment = false }

        do {
            let profileURL = try await server.start()
            let opened = await UIApplication.shared.open(profileURL, options: [:])
            guard opened else {
                await stopUDIDEnrollment()
                throw KagiError.unavailable("iOS could not open the temporary localhost enrollment profile.")
            }
            enrollmentMessage = "In Settings, install the downloaded KagiStore profile. "
                + "iOS will return here automatically."
        } catch {
            await stopUDIDEnrollment()
            enrollmentMessage = error.localizedDescription
        }
    }

    @MainActor
    func stopUDIDEnrollment() async {
        let server = udidEnrollmentServer
        udidEnrollmentServer = nil
        if let server { await server.stop() }
        let identifier = udidEnrollmentBackgroundTask?.take() ?? .invalid
        udidEnrollmentBackgroundTask = nil
        if identifier != .invalid { UIApplication.shared.endBackgroundTask(identifier) }
    }

    @MainActor
    func preparePKCS12Export() async {
        guard let account = appleIDAccounts.first(where: { $0.teamIdentifier == signedInTeamIdentifier }),
              let data = try? await container.vault.data(for: CertificateVaultKeys.appleIDCredentials(account.id)),
              let credentials = try? JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: data) else {
            errorMessage = "The signing certificate could not be loaded from Keychain."
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }
        exportedP12Document = ExportedPKCS12Document(data: credentials.p12Data)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func selectAnisetteServer(_ selection: String) {
        anisetteServerMode = selection
        switch selection {
        case "auto", "iloader": anisetteURLString = AnisetteServerCatalog.defaultURLString
        case "jkcoxson": anisetteURLString = AnisetteServerCatalog.jkcoxsonURLString
        case "sidestore": anisetteURLString = AnisetteServerCatalog.sideStoreURLString
        case "custom":
            showingAnisetteServerSheet = true
            return
        default: anisetteURLString = AnisetteServerCatalog.defaultURLString
        }
        serverHealth = nil
        serverHealthError = nil
    }

    @MainActor
    private func authenticateWithServerFailover(
        preferredURL: URL
    ) async throws -> ServerAuthenticationResult {
        var candidates = [preferredURL]
        if anisetteServerMode != "custom" && anisetteServerMode != "selfHosted" {
            for value in AnisetteServerCatalog.serverURLStrings {
                guard let candidate = URL(string: value), !candidates.contains(candidate) else { continue }
                candidates.append(candidate)
            }
        }
        let breaker = AnisetteServerCircuitBreaker.shared
        var lastError: (any Error)?
        var attemptedCandidate = false
        for (index, candidate) in candidates.enumerated() {
            guard await breaker.canAttempt(candidate) else { continue }
            attemptedCandidate = true
            let record = await AnisetteRecordVault.load(serverURL: candidate, vault: container.vault)
            do {
                let preparation = try await container.appleIDSigner.authenticateAndPrepareIdentity(
                    appleIDEmail: email,
                    password: password,
                    deviceUDID: deviceUDID,
                    deviceName: developerDeviceName,
                    anisetteServerURL: candidate,
                    existingAnisetteRecord: record,
                    requestTimeout: container.anisetteRequestTimeout
                ) { sentViaSMS in
                    await requestTwoFactorCode(sentViaSMS: sentViaSMS)
                }
                await breaker.recordSuccess(for: candidate)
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
                guard index + 1 < candidates.count, isRetryableServerRejection(error) else { throw error }
            }
        }
        if !attemptedCandidate {
            throw KagiError.unavailable("All configured Anisette servers are cooling down after recent failures.")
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
        case 0: "Auto · iloader"
        case 1: "jkcoxson · Mac"
        case 2: "SideStore · Mac"
        default: "Server \(index + 1)"
        }
    }

    func anisetteServerTitle(for server: String) -> String {
        guard let index = AnisetteServerCatalog.serverURLStrings.firstIndex(of: server) else {
            return "Custom HTTPS server"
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
