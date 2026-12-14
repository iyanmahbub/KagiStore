// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftData
import SwiftUI

extension ImportCertificateSheet {
    @MainActor
    func recordCertificateImport(
        stage: String,
        severity: DiagnosticSeverity,
        summary: String,
        technicalDetail: String? = nil,
        errorCode: String? = nil,
        state: [String: String] = [:]
    ) async {
        let level = severity == .error ? "[ERROR]" : "[INFO]"
        await container.diagnostics.record(
            domain: .certificates,
            operation: "certificate-import",
            stage: stage,
            severity: severity,
            errorCode: errorCode,
            humanSummary: "[CERTIFICATES] \(level) \(summary)",
            technicalDetail: technicalDetail,
            state: state
        )
    }

    @MainActor
    func performImport() async {
        guard let p12URL else { return }
        isImporting = true
        defer { isImporting = false }
        await recordCertificateImport(
            stage: "validation-started",
            severity: .info,
            summary: "Password-protected certificate validation started."
        )
        do {
            let files = try await readCredentialFiles(p12URL: p12URL, provisionURL: provisionURL)
            guard let certificate = try await makeCertificate(
                p12Data: files.p12Data,
                provisionData: files.provisionData
            ) else {
                errorMessage = "Could not unlock .p12 file. Check the password and try again."
                await recordCertificateImport(
                    stage: "validation-failed",
                    severity: .error,
                    summary: "The .p12 file could not be opened with the supplied password."
                )
                return
            }
            await recordCertificateImport(
                stage: "validation-completed",
                severity: .info,
                summary: "Certificate, profile, and key authorization checks passed."
            )
            try await persistImportedCertificate(
                certificate,
                p12Data: files.p12Data,
                provisionData: files.provisionData
            )
            await recordCertificateImport(
                stage: "import-completed",
                severity: .info,
                summary: "Certificate credentials were saved to the vault."
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            let nsError = error as NSError
            await recordCertificateImport(
                stage: "import-failed",
                severity: .error,
                summary: "Certificate import failed.",
                technicalDetail: error.localizedDescription,
                errorCode: "\(nsError.domain):\(nsError.code)"
            )
        }
    }

    func readCredentialFiles(
        p12URL: URL,
        provisionURL: URL?
    ) async throws -> (p12Data: Data, provisionData: Data?) {
        let maximumFileSize = AppContainer.maximumIncomingCredentialFileSize
        return try await Task.detached(priority: .userInitiated) {
            (
                p12Data: try BoundedFileReader.read(from: p12URL, maximumSize: maximumFileSize),
                provisionData: try provisionURL.map {
                    try BoundedFileReader.read(from: $0, maximumSize: maximumFileSize)
                }
            )
        }.value
    }

    @MainActor
    func makeCertificate(
        p12Data: Data,
        provisionData: Data?
    ) async throws -> StoredCertificate? {
        guard let extracted = OCSPRevocationChecker.extractCertificatesFromPKCS12(
            data: p12Data,
            password: password
        ) else { return nil }
        let certSummary = try OCSPRevocationChecker.parseCertificate(der: extracted.leaf)
        let profile: [String: Any]?
        if let provisionData {
            profile = try MobileProvisionParser.propertyList(from: provisionData)
        } else {
            profile = nil
        }
        if let profile {
            guard MobileProvisionParser.authorizesDeveloperCertificate(extracted.leaf, in: profile) else {
                throw KagiError.invalidInput("The .p12 certificate is not authorized by this provisioning profile.")
            }
            let profileTeamID = (profile["TeamIdentifier"] as? [String])?.first
            if let certificateTeamID = certSummary.organizationalUnit,
               let profileTeamID,
               certificateTeamID != profileTeamID {
                throw KagiError.invalidInput("The certificate Team ID does not match the profile Team ID.")
            }
        }
        let deviceMatch = profile.map { container.udidMatcher.evaluate(propertyList: $0, deviceUDID: deviceUDID) }
        let entitlements = (profile?["Entitlements"] as? [String: Any]) ?? [:]
        let xmlData = try? PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        let entitlementsXML = xmlData.flatMap { String(data: $0, encoding: .utf8) }
        let status = await container.ocspChecker.checkPKCS12(
            data: p12Data,
            password: password,
            mobileProvisionData: provisionData
        )
        let expiration = effectiveExpiration(certificate: certSummary.notAfter, profile: deviceMatch?.expirationDate)
        let resolvedName = nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? certSummary.commonName
            : nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let certificate = StoredCertificate(
            name: resolvedName,
            expirationDate: expiration,
            teamName: deviceMatch?.teamName ?? certSummary.organization,
            teamIdentifier: deviceMatch?.teamIdentifier ?? certSummary.organizationalUnit,
            serialNumberHex: certSummary.serialNumberHex,
            distributionKindRaw: deviceMatch?.distributionKind.rawValue ?? "unknown",
            provisionsAllDevices: deviceMatch?.provisionsAllDevices ?? false,
            provisionedDevices: deviceMatch?.provisionedDevices ?? [],
            appGroups: deviceMatch?.appGroups ?? [],
            entitlementKeys: deviceMatch?.entitlementKeys ?? [],
            entitlementsXML: entitlementsXML
        )
        certificate.applyRevocationStatus(status)
        return certificate
    }

    func effectiveExpiration(certificate: Date?, profile: Date?) -> Date? {
        if let certificate, let profile { return min(certificate, profile) }
        return certificate ?? profile
    }

    @MainActor
    func persistImportedCertificate(
        _ certificate: StoredCertificate,
        p12Data: Data,
        provisionData: Data?
    ) async throws {
        let keys = [
            CertificateVaultKeys.p12(certificate.id),
            CertificateVaultKeys.password(certificate.id),
            CertificateVaultKeys.provision(certificate.id)
        ]
        var inserted = false
        await recordCertificateImport(
            stage: "vault-persistence-started",
            severity: .info,
            summary: "Validated credential data is being saved to Keychain and Library metadata."
        )
        do {
            try await container.vault.save(p12Data, for: keys[0])
            try await container.vault.save(Data(password.utf8), for: keys[1])
            if let provisionData { try await container.vault.save(provisionData, for: keys[2]) }
            modelContext.insert(certificate)
            inserted = true
            try modelContext.save()
        } catch {
            if inserted { modelContext.delete(certificate) }
            for key in keys { try? await container.vault.delete(key) }
            let nsError = error as NSError
            await recordCertificateImport(
                stage: "vault-persistence-failed",
                severity: .error,
                summary: "Credential data could not be saved; partial Keychain entries were removed.",
                technicalDetail: error.localizedDescription,
                errorCode: "\(nsError.domain):\(nsError.code)"
            )
            throw error
        }
        await recordCertificateImport(
            stage: "vault-persistence-completed",
            severity: .info,
            summary: "Credential data and certificate metadata were saved successfully."
        )
        if let provisionData { _ = await container.populateDeviceUDID(fromProvisioningProfile: provisionData) }
        container.refreshCertificateHealthWidget()
    }
}
