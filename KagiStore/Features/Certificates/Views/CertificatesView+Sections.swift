// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UserNotifications

extension CertificatesView {
    @MainActor
    func loadInstalledAppIDBundles() async {
        let snapshots = libraryApps.map { app in
            (
                bundleIdentifier: app.bundleIdentifier,
                displayName: app.name,
                archiveURL: app.resolveArchiveURL(for: app.originalArchiveURL) ?? app.resolvedArchiveURL
            )
        }
        let bundles = await Task.detached(priority: .utility) {
            var values: [AppleIDInstalledBundle] = []
            for snapshot in snapshots {
                values.append(AppleIDInstalledBundle(
                    bundleIdentifier: snapshot.bundleIdentifier,
                    displayName: snapshot.displayName
                ))
                if let archiveURL = snapshot.archiveURL,
                   let extensions = try? EmbeddedProvisioningProfileReader.extensionBundleIdentifiers(in: archiveURL) {
                    values.append(contentsOf: extensions.map {
                        AppleIDInstalledBundle(
                            bundleIdentifier: $0,
                            displayName: "\(snapshot.displayName) extension"
                        )
                    })
                }
            }
            return values
        }.value
        guard !Task.isCancelled else { return }
        installedAppIDBundles = bundles
    }

    @MainActor
    func checkAllCertificates() async {
        guard !isCheckingAll else { return }
        isCheckingAll = true
        defer { isCheckingAll = false }
        await container.logger.record(.certificateCheckStarted)
        var failed = false
        var newlyRevoked: [String] = []
        for certificate in certificates {
            guard let p12 = try? await container.vault.data(for: CertificateVaultKeys.p12(certificate.id)),
                  let passwordData = try? await container.vault.data(
                    for: CertificateVaultKeys.password(certificate.id)
                  ) else { continue }
            let password = String(data: passwordData, encoding: .utf8) ?? ""
            let profile = try? await container.vault.data(for: CertificateVaultKeys.provision(certificate.id))
            let previous = certificate.revocationStatus
            let status = await container.ocspChecker.checkPKCS12(
                data: p12,
                password: password,
                mobileProvisionData: profile
            )
            if status == .checkFailed { failed = true }
            if case .valid = previous, case .revoked = status { newlyRevoked.append(certificate.name) }
            certificate.applyRevocationStatus(status)
        }
        try? modelContext.save()
        container.refreshCertificateHealthWidget()
        await container.logger.record(failed ? .certificateCheckFailed : .certificateCheckCompleted)
        if !newlyRevoked.isEmpty {
            let names = newlyRevoked.joined(separator: ", ")
            alertMessage = "Apple reports a revoked signing identity: \(names). "
                + "Stop using it and re-sign affected apps."
            await postRevocationNotification(for: names)
        }
    }

    private nonisolated static func notificationAuthorizationStatus(
        from center: UNUserNotificationCenter
    ) async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            center.getNotificationSettings { @Sendable settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    @MainActor
    private func postRevocationNotification(for names: String) async {
        let center = UNUserNotificationCenter.current()
        let authorizationStatus = await Self.notificationAuthorizationStatus(from: center)
        guard authorizationStatus == .authorized || authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = "Signing identity revoked"
        content.body = "\(names) was reported revoked. Review affected apps."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "certificate-revoked-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        await withCheckedContinuation { continuation in
            center.add(request) { @Sendable _ in
                continuation.resume()
            }
        }
    }

    @MainActor
    func deleteCertificate(_ certificate: StoredCertificate) {
        let id = certificate.id
        modelContext.delete(certificate)
        try? modelContext.save()
        container.refreshCertificateHealthWidget()
        Task {
            try? await container.vault.delete(CertificateVaultKeys.p12(id))
            try? await container.vault.delete(CertificateVaultKeys.password(id))
            try? await container.vault.delete(CertificateVaultKeys.provision(id))
        }
    }

    @MainActor
    func refreshAllAppleIDUsage() async {
        guard refreshingAppleIDAccountID == nil, !refreshingAllAppleIDAccounts, !appleIDAccounts.isEmpty else { return }
        refreshingAllAppleIDAccounts = true
        defer { refreshingAllAppleIDAccounts = false }
        let outcomes = await AppleIDUsageRefresher.refreshAll(
            accounts: appleIDAccounts,
            container: container,
            modelContext: modelContext
        )
        let refreshed = outcomes.filter { outcome in
            if case .succeeded = outcome { return true }
            return false
        }.count
        let failures = outcomes.compactMap { outcome -> String? in
            guard case .failed(let failure) = outcome else { return nil }
            return "Team \(failure.teamIdentifier): \(failure.summary)"
        }
        let cancelled = outcomes.contains { if case .cancelled = $0 { return true }; return false }
        var lines = ["Refreshed \(refreshed) of \(appleIDAccounts.count) saved team(s)."]
        lines.append(contentsOf: failures)
        if cancelled { lines.append("Batch refresh was cancelled; unstarted teams were left unchanged.") }
        alertMessage = lines.joined(separator: "\\n")
    }

    @MainActor
    func refreshAppleIDUsage(_ account: StoredAppleIDAccount) async {
        guard refreshingAppleIDAccountID == nil else { return }
        refreshingAppleIDAccountID = account.id
        defer { refreshingAppleIDAccountID = nil }
        do {
            let usage = try await AppleIDUsageRefresher.refresh(
                account: account,
                container: container,
                modelContext: modelContext
            )
            alertMessage = "Apple reports \(usage.registeredAppIDCount) active App IDs. "
                + "\(usage.availableWeeklyAppIDs) of \(usage.maximumWeeklyAppIDs) new-ID slots remain in the rolling week."
        } catch { alertMessage = error.localizedDescription }
    }
}
