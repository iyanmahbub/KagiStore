// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftData
import SwiftUI

extension ImportCertificateSheet {
    @MainActor
    func performImport() async {
        guard let p12URL, let provisionURL else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            let files = try await readCredentialFiles(p12URL: p12URL, provisionURL: provisionURL)
            guard let certificate = try await makeCertificate(
                p12Data: files.p12Data,
                provisionData: files.provisionData
            ) else {
                errorMessage = "Could not unlock .p12 file. Check the password and try again."
                return
            }
            try await persistImportedCertificate(
                certificate,
                p12Data: files.p12Data,
                provisionData: files.provisionData
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func readCredentialFiles(
        p12URL: URL,
        provisionURL: URL
    ) async throws -> (p12Data: Data, provisionData: Data) {
        let maximumFileSize = AppContainer.maximumIncomingCredentialFileSize
        return try await Task.detached(priority: .userInitiated) {
            (
                p12Data: try BoundedFileReader.read(from: p12URL, maximumSize: maximumFileSize),
                provisionData: try BoundedFileReader.read(from: provisionURL, maximumSize: maximumFileSize)
            )
        }.value
    }

    @MainActor
    func makeCertificate(
        p12Data: Data,
        provisionData: Data
    ) async throws -> StoredCertificate? {
        guard let extracted = OCSPRevocationChecker.extractCertificatesFromPKCS12(
            data: p12Data,
            password: password
        ) else { return nil }
        let certSummary = try OCSPRevocationChecker.parseCertificate(der: extracted.leaf)
        let profile = try MobileProvisionParser.propertyList(from: provisionData)
        guard MobileProvisionParser.authorizesDeveloperCertificate(extracted.leaf, in: profile) else {
            throw KagiError.invalidInput(
                "The .p12 certificate is not authorized by this provisioning profile."
            )
        }
        let profileTeamID = (profile["TeamIdentifier"] as? [String])?.first
        if let certificateTeamID = certSummary.organizationalUnit,
           let profileTeamID,
           certificateTeamID != profileTeamID {
            throw KagiError.invalidInput("The certificate Team ID does not match the profile Team ID.")
        }
        let deviceMatch = container.udidMatcher.evaluate(propertyList: profile, deviceUDID: deviceUDID)
        let entitlements = (profile["Entitlements"] as? [String: Any]) ?? [:]
        let xmlData = try? PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        let entitlementsXML = xmlData.flatMap { String(data: $0, encoding: .utf8) }
        let status = await container.ocspChecker.checkPKCS12(
            data: p12Data,
            password: password,
            mobileProvisionData: provisionData
        )
        let expiration = effectiveExpiration(certificate: certSummary.notAfter, profile: deviceMatch.expirationDate)
        let resolvedName = nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? certSummary.commonName
            : nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let certificate = StoredCertificate(
            name: resolvedName,
            expirationDate: expiration,
            teamName: deviceMatch.teamName ?? certSummary.organization,
            teamIdentifier: deviceMatch.teamIdentifier ?? certSummary.organizationalUnit,
            serialNumberHex: certSummary.serialNumberHex,
            distributionKindRaw: deviceMatch.distributionKind.rawValue,
            provisionsAllDevices: deviceMatch.provisionsAllDevices,
            provisionedDevices: deviceMatch.provisionedDevices,
            appGroups: deviceMatch.appGroups,
            entitlementKeys: deviceMatch.entitlementKeys,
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
        provisionData: Data
    ) async throws {
        try await container.vault.save(p12Data, for: CertificateVaultKeys.p12(certificate.id))
        try await container.vault.save(Data(password.utf8), for: CertificateVaultKeys.password(certificate.id))
        try await container.vault.save(provisionData, for: CertificateVaultKeys.provision(certificate.id))
        _ = await container.populateDeviceUDID(fromProvisioningProfile: provisionData)
        modelContext.insert(certificate)
        try modelContext.save()
        container.refreshCertificateHealthWidget()
    }
}
