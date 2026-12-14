// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftUI
import UIKit

extension LibraryView {
    @MainActor
    func performSelfHeal() async {
        guard !isSelfHealing else { return }
        isSelfHealing = true
        defer { isSelfHealing = false }

        let healthyCert = certificates
            .filter { cert in
                cert.revocationStatus.isUsableForSigning
                    && ((cert.expirationDate ?? .distantFuture) > Date())
            }
            .sorted { ($0.expirationDate ?? .distantPast) > ($1.expirationDate ?? .distantPast) }
            .first
        let fallbackAppleID = appleIDAccounts.first
        guard healthyCert != nil || fallbackAppleID != nil else {
            statusMessage = """
            Import an active certificate or sign in with a Free Apple ID before running certificate renewal.
            """
            return
        }

        let healedCount = await renewAffectedApps(
            healthyCert: healthyCert,
            fallbackAppleID: fallbackAppleID
        )
        guard healedCount > 0 else { return }
        try? modelContext.save()
        await container.indexLibraryForSpotlight()
        statusMessage = """
        Certificate renewal re-signed \(healedCount) app(s) with preserved bundle identifiers and tweaks.
        """
    }

    @MainActor
    private func renewAffectedApps(
        healthyCert: StoredCertificate?,
        fallbackAppleID: StoredAppleIDAccount?
    ) async -> Int {
        var healedCount = 0
        for target in affectedSignedApps {
            guard let source = target.renewalSource() else { continue }
            do {
                guard let outcome = try await resign(
                    target,
                    source: source,
                    healthyCert: healthyCert,
                    fallbackAppleID: fallbackAppleID
                ) else { continue }
                if source.isPreviouslySigned, source.archive != outcome.artifact.signedIPAURL {
                    try? FileManager.default.removeItem(at: source.archive)
                }
                target.archiveURL = outcome.artifact.signedIPAURL
                target.signedCertificateID = outcome.certificateID
                target.signingIdentityName = outcome.artifact.signingIdentityName
                target.signedViaAppleID = outcome.artifact.signedViaAppleID
                target.signedAt = .now
                target.expirationDate = outcome.artifact.expirationDate
                healedCount += 1
            } catch {
                statusMessage = "Certificate renewal stopped on \(target.name): \(error.localizedDescription)"
                break
            }
        }
        return healedCount
    }

    /// Re-signs one affected app with the healthiest certificate, falling back to a Free Apple ID.
    /// Returns `nil` when neither identity has usable credentials in the Keychain.
    func resign(
        _ target: StoredLibraryApp,
        source: LibraryRenewalSource,
        healthyCert: StoredCertificate?,
        fallbackAppleID: StoredAppleIDAccount?
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?)? {
        let configuration = signingConfiguration(
            for: target,
            source: source,
            fallbackCertificate: healthyCert
        )
        let sourceArchive = source.archive
        let hostOSVersion = UIDevice.current.systemVersion
        if let certificateResult = try await signWithCertificate(
            healthyCert,
            sourceArchive: sourceArchive,
            configuration: configuration,
            hostOSVersion: hostOSVersion
        ) {
            return certificateResult
        }
        return try await signWithAppleID(
            fallbackAppleID,
            sourceArchive: sourceArchive,
            configuration: configuration,
            hostOSVersion: hostOSVersion
        )
    }

    func signingConfiguration(
        for target: StoredLibraryApp,
        source: LibraryRenewalSource,
        fallbackCertificate: StoredCertificate?
    ) -> SigningConfiguration {
        let targetCertificate = target.signedCertificateID.flatMap { certificateID in
            certificates.first { $0.id == certificateID }
        } ?? fallbackCertificate
        // A previously signed archive already contains its tweaks and clone suffix, so neither is added again.
        let preservedTweaks = source.isPreviouslySigned ? [] : tweaks
            .filter {
                target.injectedTweakNames.contains($0.fileURL.lastPathComponent)
                    || target.injectedTweakNames.contains($0.name)
            }
            .map { TweakItem(id: $0.id, name: $0.name, fileURL: $0.fileURL, isEnabled: true) }
        return SigningConfiguration(
            customBundleIdentifier: target.bundleIdentifier,
            customDisplayName: target.name,
            customVersion: target.version,
            customEntitlementsXML: target.customEntitlementsXML,
            selectedAppGroups: targetCertificate?.appGroups,
            slimmingOptions: IPASlimmingOptions(cloneSuffix: source.isPreviouslySigned ? nil : target.cloneSuffix),
            tweaks: preservedTweaks
        )
    }

    func signWithCertificate(
        _ certificate: StoredCertificate?,
        sourceArchive: URL,
        configuration: SigningConfiguration,
        hostOSVersion: String
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?)? {
        guard let certificate,
              let p12Data = try await container.vault.data(for: CertificateVaultKeys.p12(certificate.id)),
              let passwordData = try await container.vault.data(
                  for: CertificateVaultKeys.password(certificate.id)
              ),
              let profileData = try await container.vault.data(
                  for: CertificateVaultKeys.provision(certificate.id)
              ) else {
            return nil
        }
        let password = String(data: passwordData, encoding: .utf8) ?? ""
        let artifact = try await container.certificateSigner.signIPA(
            archiveURL: sourceArchive,
            p12Data: p12Data,
            p12Password: password,
            mobileProvisionData: profileData,
            configuration: configuration,
            hostOSVersion: hostOSVersion,
            deviceUDID: deviceUDID,
            revocationStatus: certificate.revocationStatus,
            outputDirectory: container.signedArchivesDirectory
        )
        return (artifact, certificate.id)
    }

    func signWithAppleID(
        _ account: StoredAppleIDAccount?,
        sourceArchive: URL,
        configuration: SigningConfiguration,
        hostOSVersion: String
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?)? {
        guard let account,
              let credentialData = try await container.vault.data(
                  for: CertificateVaultKeys.appleIDCredentials(account.id)
              ),
              let credentials = try? JSONDecoder().decode(
                  AppleIDDeveloperCredentials.self,
                  from: credentialData
              ) else {
            return nil
        }
        let existingRecord = await AnisetteRecordVault.load(
            serverURL: account.anisetteServerURL,
            vault: container.vault
        )
        let result = try await container.appleIDSigner.signIPAWithAppleIDAndRecord(
            archiveURL: sourceArchive,
            credentials: credentials,
            deviceUDID: deviceUDID,
            deviceName: UIDevice.current.name,
            configuration: configuration,
            hostOSVersion: hostOSVersion,
            existingAnisetteRecord: existingRecord,
            requestTimeout: container.anisetteRequestTimeout,
            outputDirectory: container.signedArchivesDirectory
        )
        try await AnisetteRecordVault.save(
            result.anisetteRecord,
            serverURL: account.anisetteServerURL,
            vault: container.vault
        )
        try await container.vault.save(
            result.provisioningProfileData,
            for: CertificateVaultKeys.appleIDProvision(
                account.id,
                bundleIdentifier: result.profileBundleIdentifier
            )
        )
        return (result.artifact, nil)
    }
}
