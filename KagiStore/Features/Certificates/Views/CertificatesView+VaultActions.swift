// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

extension CertificatesView {
    @MainActor
    func loadCertificateIssuerNames() async {
        var issuers = certificateIssuerNames.filter { id, _ in certificates.contains { $0.id == id } }
        for certificate in certificates where issuers[certificate.id] == nil {
            guard let p12 = try? await container.vault.data(for: CertificateVaultKeys.p12(certificate.id)),
                  let passwordData = try? await container.vault.data(
                    for: CertificateVaultKeys.password(certificate.id)
                  ),
                  let password = String(data: passwordData, encoding: .utf8) else { continue }
            let issuer = await Task.detached(priority: .utility) {
                guard let extracted = OCSPRevocationChecker.extractCertificatesFromPKCS12(
                    data: p12,
                    password: password
                ), let summary = try? OCSPRevocationChecker.parseCertificate(der: extracted.leaf) else {
                    return nil as String?
                }
                return summary.issuerCommonName
            }.value
            if let issuer { issuers[certificate.id] = issuer }
            guard !Task.isCancelled else { return }
        }
        certificateIssuerNames = issuers
    }

    func signedApps(for identity: VaultWalletIdentity) -> [StoredLibraryApp] {
        guard let certificate = identity.certificate else { return [] }
        return libraryApps.filter { $0.signedCertificateID == certificate.id }
    }

    func setActive(_ identity: VaultWalletIdentity) {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.78)) {
            activeVaultIdentityID = identity.id
            if let certificate = identity.certificate { activeCertificateIdentityID = certificate.id.uuidString }
        }
        container.refreshCertificateHealthWidget()
    }

    func openDetails(for identity: VaultWalletIdentity) {
        if activeIdentity?.id != identity.id { setActive(identity) }
        expandedFingerprint = ""
        withAnimation(reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.84)) {
            expandedIdentityID = identity.id
        }
        if let certificate = identity.certificate {
            Task { expandedFingerprint = await certificateFingerprint(certificate) }
        }
    }

    @MainActor
    func certificateFingerprint(_ certificate: StoredCertificate) async -> String {
        guard let p12 = try? await container.vault.data(for: CertificateVaultKeys.p12(certificate.id)),
              let passwordData = try? await container.vault.data(for: CertificateVaultKeys.password(certificate.id)),
              let password = String(data: passwordData, encoding: .utf8),
              let extracted = OCSPRevocationChecker.extractCertificatesFromPKCS12(data: p12, password: password) else {
            return "Unavailable"
        }
        return Data(SHA256.hash(data: extracted.leaf)).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    func closeDetails() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.88)) { expandedIdentityID = nil }
    }

    func refreshIdentity(_ identity: VaultWalletIdentity) {
        if let certificate = identity.certificate {
            Task { await checkCertificate(certificate) }
        } else if let account = identity.account {
            Task { await refreshAppleIDUsage(account) }
        }
    }

    func removeIdentity(_ identity: VaultWalletIdentity) {
        closeDetails()
        if let certificate = identity.certificate { deleteCertificate(certificate) }
        if let account = identity.account { deleteAppleIDAccount(account) }
        if activeVaultIdentityID == identity.id { activeVaultIdentityID = "" }
    }

    func manageIdentity(_ identity: VaultWalletIdentity) {
        if let certificate = identity.certificate { detailCertificate = certificate }
        if identity.account != nil { showingProfileSwitcher = false; showingAppleIDSheet = true }
    }

    @MainActor
    func checkCertificate(_ certificate: StoredCertificate) async {
        guard let p12Data = try? await container.vault.data(for: CertificateVaultKeys.p12(certificate.id)),
              let passwordData = try? await container.vault.data(
                for: CertificateVaultKeys.password(certificate.id)
              ) else {
            alertMessage = "The protected certificate material is unavailable in the local vault."
            return
        }
        let password = String(data: passwordData, encoding: .utf8) ?? ""
        let profile = try? await container.vault.data(for: CertificateVaultKeys.provision(certificate.id))
        let status = await container.ocspChecker.checkPKCS12(
            data: p12Data,
            password: password,
            mobileProvisionData: profile
        )
        certificate.applyRevocationStatus(status)
        try? modelContext.save()
        container.refreshCertificateHealthWidget()
    }

    @MainActor
    func revokeAccountCertificate(_ account: StoredAppleIDAccount) async {
        guard !account.certificateSerialNumber.isEmpty else {
            alertMessage = "No active development certificate serial is stored for this Apple ID."
            return
        }
        do {
            let key = CertificateVaultKeys.appleIDCredentials(account.id)
            guard let data = try await container.vault.data(for: key) else {
                throw KagiError.unavailable("The saved Apple ID session is missing from Keychain. Sign in again.")
            }
            let credentials = try JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: data)
            let record = await AnisetteRecordVault.load(serverURL: account.anisetteServerURL, vault: container.vault)
            let updatedRecord = try await container.appleIDSigner.revokeDevelopmentCertificate(
                serialNumber: account.certificateSerialNumber,
                credentials: credentials,
                existingAnisetteRecord: record,
                requestTimeout: container.anisetteRequestTimeout
            )
            try await AnisetteRecordVault.save(
                updatedRecord,
                serverURL: account.anisetteServerURL,
                vault: container.vault
            )
            account.certificateSerialNumber = ""
            account.expirationDate = .now
            account.updatedAt = .now
            var updatedCredentials = credentials
            updatedCredentials.summary.certificateSerialNumber = ""
            updatedCredentials.summary.expirationDate = .now
            try await container.vault.save(try JSONEncoder().encode(updatedCredentials), for: key)
            try modelContext.save()
            closeDetails()
            alertMessage = "Apple revoked the development certificate. Sign in again to generate a replacement."
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    @MainActor
    func updateExpiryReminderSettings() async {
        if UserDefaults.standard.bool(forKey: "expiryRemindersEnabled") {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
        await container.scheduleExpiryReminders()
    }

    @MainActor
    func importPairingRecord(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result { alertMessage = error.localizedDescription }
            return
        }
        Task {
            do {
                let maxSize = Int64(PairingFileValidator.maximumFileSize)
                let data = try await Task.detached(priority: .userInitiated) {
                    let directory = try SecurityScopedFileCopier.applicationSupportDirectory()
                    let staged = try SecurityScopedFileCopier.copy(
                        from: url,
                        to: directory,
                        maximumSize: maxSize
                    )
                    defer { try? FileManager.default.removeItem(at: staged) }
                    return try BoundedFileReader.read(from: staged, maximumSize: maxSize)
                }.value
                _ = try await container.pairingFileStore.importFile(
                    data,
                    suggestedName: url.deletingPathExtension().lastPathComponent
                )
                await checkTunnel()
            } catch { alertMessage = error.localizedDescription }
        }
    }

    @MainActor
    func checkTunnel() async {
        checkingTunnel = true
        defer { checkingTunnel = false }
        tunnelAvailable = await TunnelHeartbeatChecker().isAvailable()
    }
}
