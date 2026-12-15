// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import UIKit
import UserNotifications

private struct AutomaticRefreshContext {
    let certificates: [StoredCertificate]
    let healthyCertificates: [StoredCertificate]
    let accountCredentials: AppleIDDeveloperCredentials?
    let tweaks: [StoredTweak]
    let now: Date
}

private struct ExpiryNotificationCandidate: Sendable {
    let identifier: String
    let title: String
    let expiration: Date
    let renewalURL: URL
}

private struct ReplacementSigningRequest {
    let app: StoredLibraryApp
    let source: LibraryRenewalSource
    let certificateRevoked: Bool
    let healthyCertificates: [StoredCertificate]
    let accountCredentials: AppleIDDeveloperCredentials?
    let configuration: SigningConfiguration
    let now: Date

    var sourceArchive: URL { source.archive }
}

extension AppContainer {
    nonisolated private func pendingNotificationIdentifiers(
        from center: UNUserNotificationCenter
    ) async -> [String] {
        await withCheckedContinuation { continuation in
            center.getPendingNotificationRequests { @Sendable requests in
                continuation.resume(returning: requests.map(\.identifier))
            }
        }
    }

    nonisolated private func notificationAuthorizationStatus(
        from center: UNUserNotificationCenter
    ) async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            center.getNotificationSettings { @Sendable settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    private func addExpiryReminder(_ request: UNNotificationRequest) async {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().add(request) { @Sendable _ in
                continuation.resume()
            }
        }
    }

    func scheduleExpiryReminders() async {
        guard !ProcessInfo.processInfo.arguments.contains("--uitesting") else { return }
        let center = UNUserNotificationCenter.current()
        let pendingIdentifiers = await pendingNotificationIdentifiers(from: center)
        let oldIdentifiers = pendingIdentifiers.filter {
            $0.hasPrefix("expiry-reminder.") || $0.hasPrefix("kagistore-expiry-")
        }
        center.removePendingNotificationRequests(withIdentifiers: oldIdentifiers)
        guard UserDefaults.standard.bool(forKey: "expiryRemindersEnabled") else { return }
        let authorizationStatus = await notificationAuthorizationStatus(from: center)
        guard authorizationStatus == .authorized || authorizationStatus == .provisional else { return }

        let context = persistence.container.mainContext
        let certificates = (try? context.fetch(FetchDescriptor<StoredCertificate>())) ?? []
        let apps = (try? context.fetch(FetchDescriptor<StoredLibraryApp>())) ?? []
        let certificateCandidates = certificates.compactMap { certificate -> ExpiryNotificationCandidate? in
            guard let expiration = certificate.expirationDate,
                  let renewalURL = expiryRenewalURL(bundleIdentifier: nil) else { return nil }
            return ExpiryNotificationCandidate(
                identifier: "expiry-reminder.certificate.\(certificate.id.uuidString)",
                title: certificate.name,
                expiration: expiration,
                renewalURL: renewalURL
            )
        }
        let appCandidates = apps.compactMap { app -> ExpiryNotificationCandidate? in
            guard app.originKind == "signed", let expiration = app.expirationDate,
                  let renewalURL = expiryRenewalURL(bundleIdentifier: app.bundleIdentifier) else { return nil }
            return ExpiryNotificationCandidate(
                identifier: "expiry-reminder.app.\(app.id.uuidString)",
                title: app.name,
                expiration: expiration,
                renewalURL: renewalURL
            )
        }

        for candidate in certificateCandidates + appCandidates {
            for occurrence in ExpiryReminderPlanner.occurrences(
                expirationDate: candidate.expiration,
                now: .now
            ) {
                let content = UNMutableNotificationContent()
                content.title = "\(configuration.displayName) signing expires soon"
                content.body = "\(candidate.title) expires in \(occurrence.hoursBeforeExpiry) hours. Tap Renew Now to refresh it."
                content.sound = .default
                content.categoryIdentifier = "APP_EXPIRY_REMINDER"
                content.userInfo = ["renewalURL": candidate.renewalURL.absoluteString]
                let interval = occurrence.fireDate.timeIntervalSinceNow
                guard interval > 0 else { continue }
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
                let request = UNNotificationRequest(
                    identifier: "\(candidate.identifier).\(occurrence.hoursBeforeExpiry)",
                    content: content,
                    trigger: trigger
                )
                await addExpiryReminder(request)
            }
        }
    }

    private func expiryRenewalURL(bundleIdentifier: String?) -> URL? {
        var components = URLComponents()
        components.scheme = configuration.urlScheme
        components.host = "renew"
        if let bundleIdentifier {
            components.queryItems = [URLQueryItem(name: "bundleid", value: bundleIdentifier)]
        }
        return components.url
    }

    func refreshSpecificApp(bundleIdentifier: String) async throws -> Bool {
        let context = persistence.container.mainContext
        guard let app = try context.fetch(FetchDescriptor<StoredLibraryApp>())
            .first(where: { $0.bundleIdentifier == bundleIdentifier && $0.originKind == "signed" }) else {
            throw KagiError.invalidInput("No signed Library app matches that bundle identifier.")
        }
        let refreshContext = try await makeAutomaticRefreshContext(context: context)
        let refreshed = try await renewIfNeeded(app: app, context: refreshContext)
        try context.save()
        publishCertificateHealth(from: refreshContext.certificates)
        await indexLibraryForSpotlight()
        return refreshed
    }

    func performAutomaticRefresh() async throws -> (renewed: Int, skipped: Int, failed: Int) {
        try await backgroundSigningQueue.run { [self] in
            try await performAutomaticRefreshQueued()
        }
    }

    private func performAutomaticRefreshQueued() async throws -> (renewed: Int, skipped: Int, failed: Int) {
        await logger.record(.automaticRenewalStarted)
        do {
            let context = persistence.container.mainContext
            let refreshContext = try await makeAutomaticRefreshContext(context: context)
            let apps = try context.fetch(FetchDescriptor<StoredLibraryApp>())
            var renewed = 0
            var skipped = 0
            var failed = 0
            for app in apps where app.originKind == "signed" {
                try Task.checkCancellation()
                do {
                    if try await renewIfNeeded(app: app, context: refreshContext) {
                        renewed += 1
                    } else {
                        skipped += 1
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    failed += 1
                }
            }
            try Task.checkCancellation()
            try context.save()
            publishCertificateHealth(from: refreshContext.certificates)
            await indexLibraryForSpotlight()
            let event: KagiLogger.Event = failed > 0
                ? .automaticRenewalFailed
                : (renewed > 0 ? .automaticRenewalCompleted : .certificateCheckCompleted)
            await logger.record(event)
            return (renewed, skipped, failed)
        } catch {
            await logger.record(.automaticRenewalFailed)
            throw error
        }
    }

    private func makeAutomaticRefreshContext(context: ModelContext) async throws -> AutomaticRefreshContext {
        let certificates = try context.fetch(FetchDescriptor<StoredCertificate>())
        let now = Date()
        try await refreshRevocationStatus(for: certificates, now: now)

        let accounts = try context.fetch(FetchDescriptor<StoredAppleIDAccount>())
        let tweaks = try context.fetch(FetchDescriptor<StoredTweak>())
        let healthyCertificates = certificates
            .filter { $0.revocationStatus.isUsableForSigning && ($0.expirationDate ?? .distantFuture) > now }
            .sorted { ($0.expirationDate ?? .distantFuture) > ($1.expirationDate ?? .distantFuture) }
        let accountCredentials = try await credentials(for: accounts, at: now)
        return AutomaticRefreshContext(
            certificates: certificates,
            healthyCertificates: healthyCertificates,
            accountCredentials: accountCredentials,
            tweaks: tweaks,
            now: now
        )
    }

    func credentials(
        for accounts: [StoredAppleIDAccount],
        at now: Date
    ) async throws -> AppleIDDeveloperCredentials? {
        let eligibleAccounts = accounts
            .filter { $0.expirationDate > now && $0.registeredAppIDCount < $0.maxWeeklyAppIDs }
            .sorted {
                if $0.registeredAppIDCount != $1.registeredAppIDCount {
                    return $0.registeredAppIDCount < $1.registeredAppIDCount
                }
                if $0.maxWeeklyAppIDs != $1.maxWeeklyAppIDs {
                    return $0.maxWeeklyAppIDs > $1.maxWeeklyAppIDs
                }
                return $0.expirationDate > $1.expirationDate
            }
        for account in eligibleAccounts {
            guard let data = try await vault.data(for: CertificateVaultKeys.appleIDCredentials(account.id)),
                  let decoded = try? JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: data) else {
                continue
            }
            return decoded
        }
        return nil
    }

    /// Re-checks OCSP for every certificate whose cached status is older than the user's
    /// configured interval. Certificates without stored key material are skipped silently.
    private func refreshRevocationStatus(for certificates: [StoredCertificate], now: Date) async throws {
        let defaults = UserDefaults.standard
        let frequencyHours = defaults.object(forKey: "ocspCheckFrequencyHours") as? Int
            ?? max(1, defaults.integer(forKey: "ocspCheckFrequencyDays")) * 24
        let checkInterval = TimeInterval(max(0, frequencyHours)) * 3_600
        for certificate in certificates {
            try Task.checkCancellation()
            if let lastCheck = certificate.lastOCSPCheckAt,
               now.timeIntervalSince(lastCheck) < checkInterval {
                continue
            }
            guard let p12Data = try await vault.data(for: CertificateVaultKeys.p12(certificate.id)),
                  let passwordData = try await vault.data(for: CertificateVaultKeys.password(certificate.id)) else {
                continue
            }
            let password = String(data: passwordData, encoding: .utf8) ?? ""
            let profile = try await vault.data(for: CertificateVaultKeys.provision(certificate.id))
            let status = await ocspChecker.checkPKCS12(
                data: p12Data,
                password: password,
                mobileProvisionData: profile
            )
            try Task.checkCancellation()
            certificate.applyRevocationStatus(status)
        }
    }

    /// Re-signs one library app when its profile is inside the renewal window or its signing
    /// certificate was revoked. Returns `true` when a new archive replaced the old one.
    private func renewIfNeeded(
        app: StoredLibraryApp,
        context: AutomaticRefreshContext
    ) async throws -> Bool {
        guard let request = replacementSigningRequest(for: app, context: context) else { return false }
        return try await performRenewal(request)
    }

    private func replacementSigningRequest(
        for app: StoredLibraryApp,
        context: AutomaticRefreshContext
    ) -> ReplacementSigningRequest? {
        let profileExpiresSoon = app.expirationDate
            .map { $0.timeIntervalSince(context.now) <= AutoRefreshScheduler.renewalWindow } ?? false
        let appCertificateStatus = app.signedCertificateID.flatMap { id in
            context.certificates.first { $0.id == id }?.revocationStatus
        }
        let certificateRevoked: Bool
        if case .some(.revoked) = appCertificateStatus {
            certificateRevoked = true
        } else {
            certificateRevoked = false
        }
        let keepAppsSigned = UserDefaults.standard.object(forKey: "keepAppsSigned") as? Bool ?? true
        let selfHealRevokedApps = UserDefaults.standard.object(forKey: "selfHealRevokedApps") as? Bool ?? true
        let shouldRenew = keepAppsSigned
            && (profileExpiresSoon || (selfHealRevokedApps && certificateRevoked))
        guard shouldRenew, let source = app.renewalSource() else { return nil }

        // A previously signed archive already contains its tweaks and clone suffix, so neither is added again.
        let preservedTweaks = source.isPreviouslySigned ? [] : context.tweaks
            .filter {
                app.injectedTweakNames.contains($0.name)
                    || app.injectedTweakNames.contains($0.fileURL.lastPathComponent)
            }
            .map { TweakItem(id: $0.id, name: $0.name, fileURL: $0.fileURL, isEnabled: true) }
        let preferredCertificateID = SigningIdentityPreference.preferred(
            previousIdentityID: app.signedCertificateID,
            validCandidateIDs: context.healthyCertificates.map(\.id)
        )
        let targetCertificate = preferredCertificateID.flatMap { id in
            context.healthyCertificates.first { $0.id == id }
        }
        let signingConfiguration = SigningConfiguration(
            customBundleIdentifier: app.bundleIdentifier,
            customDisplayName: app.name,
            customVersion: app.version,
            customEntitlementsXML: app.customEntitlementsXML,
            selectedAppGroups: targetCertificate?.appGroups,
            slimmingOptions: IPASlimmingOptions(cloneSuffix: source.isPreviouslySigned ? nil : app.cloneSuffix),
            tweaks: preservedTweaks
        )
        return ReplacementSigningRequest(
            app: app,
            source: source,
            certificateRevoked: certificateRevoked,
            healthyCertificates: context.healthyCertificates,
            accountCredentials: context.accountCredentials,
            configuration: signingConfiguration,
            now: context.now
        )
    }

    private func performRenewal(_ request: ReplacementSigningRequest) async throws -> Bool {
        var generatedArchiveURL: URL?
        do {
            guard let outcome = try await signReplacement(request) else { return false }
            generatedArchiveURL = outcome.artifact.signedIPAURL
            try Task.checkCancellation()
            update(request.app, with: outcome, replacing: request.source, at: request.now)
            generatedArchiveURL = nil
            return true
        } catch is CancellationError {
            removeGeneratedArchive(at: generatedArchiveURL)
            throw CancellationError()
        } catch {
            removeGeneratedArchive(at: generatedArchiveURL)
            await logger.record(.signingFailed)
            await logger.record(.automaticRenewalFailed)
            return false
        }
    }

    private func update(
        _ app: StoredLibraryApp,
        with outcome: (artifact: SignedArchiveArtifact, certificateID: UUID?),
        replacing source: LibraryRenewalSource,
        at date: Date
    ) {
        let previousArchiveURL = app.resolvedArchiveURL
        app.archiveURL = outcome.artifact.signedIPAURL
        app.archiveRelativePath = LibraryArchiveURLResolver.relativePath(for: outcome.artifact.signedIPAURL)
        app.buildNumber = outcome.artifact.buildNumber
        // The pristine source is kept; a previously signed archive is superseded by the new one.
        if let previousArchiveURL,
           source.isPreviouslySigned || previousArchiveURL != source.archive,
           previousArchiveURL != outcome.artifact.signedIPAURL {
            try? FileManager.default.removeItem(at: previousArchiveURL)
        }
        app.signedCertificateID = outcome.certificateID
        app.signingIdentityName = outcome.artifact.signingIdentityName
        app.signedViaAppleID = outcome.artifact.signedViaAppleID
        app.signedAt = date
        app.expirationDate = outcome.artifact.expirationDate
    }

    private func removeGeneratedArchive(at url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Picks the replacement signing identity: a healthy certificate first, then a Free Apple ID.
    private func signReplacement(
        _ request: ReplacementSigningRequest
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?)? {
        if let result = try await signWithHealthyCertificate(request) {
            return result
        }
        return try await signWithAppleID(request)
    }

    private func signWithHealthyCertificate(
        _ request: ReplacementSigningRequest
    ) async throws -> HeadlessSigningOutcome? {
        let usableIDs = request.healthyCertificates.map(\.id)
        guard let selectedID = SigningIdentityPreference.preferred(
            previousIdentityID: request.app.signedCertificateID,
            validCandidateIDs: usableIDs
        ), let selected = request.healthyCertificates.first(where: { $0.id == selectedID }) else {
            return nil
        }
        return try await signHeadless(
            archiveURL: request.sourceArchive,
            certificate: selected,
            configuration: request.configuration
        )
    }

    private func signWithAppleID(
        _ request: ReplacementSigningRequest
    ) async throws -> HeadlessSigningOutcome? {
        guard let credentials = request.accountCredentials else { return nil }
        return try await signHeadless(
            archiveURL: request.sourceArchive,
            credentials: credentials,
            configuration: request.configuration
        )
    }
}
