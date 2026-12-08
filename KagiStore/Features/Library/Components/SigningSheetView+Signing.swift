// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

extension SigningSheetView {
    /// Dispatches to the certificate or Free Apple ID signer, throwing on missing credentials.
    func performSignature(
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?) {
        if method == .certificate {
            return try await signWithCertificate(sourceArchive: sourceArchive, configuration: configuration)
        }
        return try await signWithAppleID(sourceArchive: sourceArchive, configuration: configuration)
    }

    private func signWithCertificate(
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?) {
        guard let certID = selectedCertificateID,
              let certificate = certificates.first(where: { $0.id == certID }),
              let p12 = try await container.vault.data(for: CertificateVaultKeys.p12(certID)),
              let passwordData = try await container.vault.data(for: CertificateVaultKeys.password(certID)),
              let provision = try await container.vault.data(for: CertificateVaultKeys.provision(certID)) else {
            throw SigningSheetError.missingCertificateCredentials
        }
        let password = String(data: passwordData, encoding: .utf8) ?? ""
        let artifact = try await container.certificateSigner.signIPA(
            archiveURL: sourceArchive,
            p12Data: p12,
            p12Password: password,
            mobileProvisionData: provision,
            configuration: configuration,
            hostOSVersion: UIDevice.current.systemVersion,
            deviceUDID: deviceUDID,
            revocationStatus: certificate.revocationStatus,
            outputDirectory: container.signedArchivesDirectory
        )
        return (artifact, certID)
    }

    private func signWithAppleID(
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?) {
        guard let accountID = selectedAppleIDAccountID,
              let account = appleIDAccounts.first(where: { $0.id == accountID }),
              let credentialsData = try await container.vault.data(
                  for: CertificateVaultKeys.appleIDCredentials(accountID)
              ),
              let credentials = try? JSONDecoder().decode(
                  AppleIDDeveloperCredentials.self,
                  from: credentialsData
              ) else {
            throw SigningSheetError.missingAppleIDSession
        }
        let anisetteRecord = await AnisetteRecordVault.load(
            serverURL: account.anisetteServerURL,
            vault: container.vault
        )
        let result = try await container.appleIDSigner.signIPAWithAppleIDAndRecord(
            archiveURL: sourceArchive,
            credentials: credentials,
            deviceUDID: deviceUDID,
            deviceName: UIDevice.current.name,
            configuration: configuration,
            hostOSVersion: UIDevice.current.systemVersion,
            existingAnisetteRecord: anisetteRecord,
            outputDirectory: container.signedArchivesDirectory
        )
        try await AnisetteRecordVault.save(
            result.anisetteRecord,
            serverURL: account.anisetteServerURL,
            vault: container.vault
        )
        return (result.artifact, nil)
    }
}
