//
//  ImportCertificateSheet+Persistence.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Validation and vault persistence for the import sheet.
extension ImportCertificateSheet {
    @MainActor
    func performImport() async {
        guard let p12URL else { return }
        let selectedProvisionURL = provisionURL
        let importPassword = password
        isImporting = true
        defer { isImporting = false }
        do {
            let files = try await readCredentialFiles(
                p12URL: p12URL,
                provisionURL: selectedProvisionURL)
            // The kit import rejects a wrong password outright; the sheet
            // has already checked it live, so a throw here is a real error.
            let identity = try PKCS12Identity.importFrom(
                files.p12Data,
                password: importPassword)
            if let provisionData = files.provisionData {
                let profile = try ProvisioningProfile.parse(provisionData)
                guard profile.isValid() else {
                    errorMessage = "The provisioning profile is expired, not yet valid, or has an unverified Apple signature."
                    return
                }
                let authorized = try DeveloperCertificateAuthorizer.authorizes(
                    certificateDER: identity.certificateDER,
                    in: provisionData)
                guard authorized else {
                    errorMessage = "The .p12 certificate is not authorized by this provisioning profile."
                    return
                }
                if let team = identity.teamIdentifier,
                    !profile.teamIdentifiers.isEmpty,
                    !profile.matches(teamIdentifier: team)
                {
                    errorMessage = "The certificate Team ID does not match the profile Team ID."
                    return
                }
            }
            let imported = signingStore.importP12(
                data: files.p12Data,
                password: importPassword,
                profileData: files.provisionData)
            guard imported else {
                errorMessage = signingStore.lastError ?? "The certificate could not be saved to the signing vault."
                return
            }
            if signingStore.lastError != nil {
                errorMessage = signingStore.lastError
                return
            }
            if let provisionData = files.provisionData {
                _ = await environment.populateDeviceUDID(fromProvisioningProfile: provisionData)
            }
            StoreLog.shared.info(
                "certificates",
                "Imported certificate \(identity.label) through the import sheet")
            dismiss()
        } catch {
            let nsError = error as NSError
            StoreLog.shared.capture(
                error, category: "certificates", context: "Certificate import sheet")
            errorMessage = error.localizedDescription
            StoreLog.shared.error(
                "certificates",
                "Certificate import failed (\(nsError.domain): \(nsError.code)): "
                    + StoreLog.redact(error.localizedDescription))
        }
    }

    func readCredentialFiles(
        p12URL: URL,
        provisionURL: URL?
    ) async throws -> (p12Data: Data, provisionData: Data?) {
        let p12Maximum = min(
            AppEnvironment.maximumIncomingCredentialFileSize,
            Int64(PKCS12Identity.maximumImportSize))
        let profileMaximum = min(
            AppEnvironment.maximumIncomingCredentialFileSize,
            Int64(ProvisioningProfile.maximumImportSize))
        return try await Task.detached(priority: .userInitiated) {
            (
                p12Data: try readCredentialFile(from: p12URL, maximumSize: p12Maximum),
                provisionData: try provisionURL.map {
                    try readCredentialFile(from: $0, maximumSize: profileMaximum)
                }
            )
        }.value
    }
}
