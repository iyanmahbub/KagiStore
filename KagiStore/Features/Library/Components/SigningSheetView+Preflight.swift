// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO
import Signing
import Storage
import UIKit

private struct SigningPreflightCredentials {
    let mobileProvisionData: Data?
    let p12Data: Data?
    let p12Password: String
    let certificateExpirationDate: Date?
    let revocationStatus: RevocationStatus?
}

extension SigningSheetView {
    @MainActor
    func runPreflight() async {
        guard !isSigning, !isPreflighting else { return }
        isPreflighting = true
        preflightErrorMessage = nil
        preflightEstimatedDuration = nil
        errorMessage = nil
        if let sourceArchive = app.resolveArchiveURL(for: app.originalArchiveURL) ?? app.resolvedArchiveURL,
           let fileSize = (try? sourceArchive.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           fileSize >= 0 {
            preflightEstimatedDuration = SigningDurationEstimator.displayEstimate(forByteCount: UInt64(fileSize))
        }
        defer { isPreflighting = false }
        await container.diagnostics.record(
            domain: .library,
            operation: "signing-preflight",
            stage: "started",
            severity: .trace,
            engineUsed: SigningEngineMode(persistedValue: preferredSigningEngine).rawValue,
            humanSummary: "Signing pre-flight validation started."
        )
        do {
            let report = try await inspectSigningPlan()
            preflightReport = report
            await container.diagnostics.record(
                domain: .library,
                operation: "signing-preflight",
                stage: "completed",
                severity: report.issues.contains(where: { $0.severity == .error }) ? .warning : .info,
                humanSummary: "Signing pre-flight validation completed.",
                state: ["issueCount": String(report.issues.count)]
            )
        } catch {
            let nsError = error as NSError
            preflightReport = nil
            preflightErrorMessage = error.localizedDescription
            diagnosticEventID = await container.diagnostics.record(
                domain: .library,
                operation: "signing-preflight",
                stage: "failed",
                severity: .error,
                errorCode: "\(nsError.domain):\(nsError.code)",
                humanSummary: "Signing pre-flight validation failed.",
                technicalDetail: error.localizedDescription
            )
        }
    }

    @MainActor
    func inspectSigningPlan(
        configuration initialConfiguration: SigningConfiguration? = nil,
        stagedAssignments: StagedExtensionProfileAssignments? = nil
    ) async throws -> PreSignValidationReport {
        guard let sourceArchive = app.resolveArchiveURL(for: app.originalArchiveURL)
            ?? app.resolvedArchiveURL else {
            throw KagiError.invalidInput("Source .ipa file could not be found in local storage.")
        }
        let archiveAudit = try SignedArchiveAuditor().audit(libraryApp: app, useOriginalArchive: true)
        guard archiveAudit.isStructurallyValid else {
            let message = archiveAudit.findings.first(where: { $0.severity == .error })?.message
                ?? "The source IPA failed structural audit."
            throw KagiError.invalidInput(message)
        }
        try validateArchiveCaseCollisions(at: sourceArchive)

        var configuration = initialConfiguration ?? makeConfiguration()
        var stagedForCleanup: StagedExtensionProfileAssignments?
        if let stagedAssignments {
            configuration.extensionProfiles = stagedAssignments.assignments
        } else {
            let staged = try await stageExtensionProfiles()
            stagedForCleanup = staged
            configuration.extensionProfiles = staged.assignments
            configuration.strippedExtensionIdentifiers = strippedExtensionIdentifiers.sorted()
            configuration.removeUncoveredExtensions = removeUncoveredExtensions
        }
        defer {
            if let stagedForCleanup { removeStagedExtensionProfiles(stagedForCleanup) }
        }

        let inputs = try await makePreflightInputs(
            sourceArchive: sourceArchive,
            configuration: configuration
        )
        let validator = container.preSignValidator
        let slimmer = container.ipaSlimmer
        let tweakService = container.tweakService
        return try await Task.detached(priority: .userInitiated) {
            try auditPreflightArchive(
                inputs,
                validator: validator,
                slimmer: slimmer,
                tweakService: tweakService
            )
        }.value
    }

    @MainActor
    private func makePreflightInputs(
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> SigningPreflightInputs {
        let credentials = try await preflightSigningCredentials()
        var extensionProfileData: [String: Data] = [:]
        for assignment in configuration.extensionProfiles {
            extensionProfileData[assignment.extensionIdentifier] = try Data(
                contentsOf: assignment.mobileProvisionURL
            )
        }
        return SigningPreflightInputs(
            sourceArchive: sourceArchive,
            configuration: configuration,
            mobileProvisionData: credentials.mobileProvisionData,
            p12Data: credentials.p12Data,
            p12Password: credentials.p12Password,
            certificateExpirationDate: credentials.certificateExpirationDate,
            revocationStatus: credentials.revocationStatus,
            extensionProfileData: extensionProfileData,
            hostOSVersion: UIDevice.current.systemVersion,
            deviceUDID: deviceUDID
        )
    }

    @MainActor
    private func preflightSigningCredentials() async throws -> SigningPreflightCredentials {
        guard method == .certificate else {
            return SigningPreflightCredentials(
                mobileProvisionData: nil,
                p12Data: nil,
                p12Password: "",
                certificateExpirationDate: nil,
                revocationStatus: nil
            )
        }
        guard let certificateID = selectedCertificateID,
              let certificate = certificates.first(where: { $0.id == certificateID }),
              let profileData = try await container.vault.data(
                  for: CertificateVaultKeys.provision(certificateID)
              ),
              let identityData = try await container.vault.data(
                  for: CertificateVaultKeys.p12(certificateID)
              ),
              let passwordData = try await container.vault.data(
                  for: CertificateVaultKeys.password(certificateID)
              ),
              let password = String(data: passwordData, encoding: .utf8) else {
            throw SigningSheetError.missingCertificateCredentials
        }
        return SigningPreflightCredentials(
            mobileProvisionData: profileData,
            p12Data: identityData,
            p12Password: password,
            certificateExpirationDate: certificate.expirationDate,
            revocationStatus: revocationStatusForSigning(certificate.revocationStatus)
        )
    }

    @MainActor
    func stageExtensionProfiles() async throws -> StagedExtensionProfileAssignments {
        guard method == .certificate else {
            return StagedExtensionProfileAssignments(assignments: [], directory: nil)
        }
        let selectedProfiles = selectedExtensionProfileIDs.filter { entry in
            !strippedExtensionIdentifiers.contains(entry.key)
        }
        return try await ExtensionProfileAssignmentStager.stage(
            selectedProfileIDs: selectedProfiles,
            extensionIdentifiers: embeddedExtensionIdentifiers,
            eligibleProfileIDs: Set(extensionProfileCandidates.map(\.id)),
            vault: container.vault
        )
    }

    func removeStagedExtensionProfiles(_ staged: StagedExtensionProfileAssignments) {
        guard let directory = staged.directory else { return }
        try? FileManager.default.removeItem(at: directory)
    }

}

private func validateArchiveCaseCollisions(at archiveURL: URL) throws {
    let entries = try ZipArchiveService.listEntriesStreaming(at: archiveURL)
    var seen = Set<String>()
    for entry in entries {
        let slashNormalized = entry.path.replacingOccurrences(of: "\\", with: "/")
        let components = slashNormalized.split(separator: "/").filter { $0 != "." }
        guard !components.contains("..") else {
            throw KagiError.invalidInput("The IPA contains a path traversal entry.")
        }
        let normalized = components
            .map { String($0).precomposedStringWithCanonicalMapping.lowercased(with: Locale(identifier: "en_US_POSIX")) }
            .joined(separator: "/")
        guard seen.insert(normalized).inserted else {
            throw KagiError.invalidInput("The IPA contains case-colliding paths that may overwrite one another on an Apple filesystem.")
        }
    }
}

private struct SigningPreflightInputs: Sendable {
    let sourceArchive: URL
    let configuration: SigningConfiguration
    let mobileProvisionData: Data?
    let p12Data: Data?
    let p12Password: String
    let certificateExpirationDate: Date?
    let revocationStatus: RevocationStatus?
    let extensionProfileData: [String: Data]
    let hostOSVersion: String
    let deviceUDID: String
}

private func auditPreflightArchive(
    _ inputs: SigningPreflightInputs,
    validator: PreSignValidator,
    slimmer: IPASlimmer,
    tweakService: TweakLibraryService
) throws -> PreSignValidationReport {
    let fileManager = FileManager.default
    let workDirectory = fileManager.temporaryDirectory.appendingPathComponent(
        "KagiPreflight-\(UUID().uuidString)",
        isDirectory: true
    )
    try fileManager.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: workDirectory) }

    let extractedDirectory = workDirectory.appendingPathComponent("extracted", isDirectory: true)
    try ZipArchiveService.extractArchive(
        at: inputs.sourceArchive,
        to: extractedDirectory,
        maximumUncompressedBytes: ZipArchiveService.defaultMaximumUncompressedBytes,
        fileManager: fileManager
    )
    guard let appBundleURL = extractedDirectory.firstPayloadAppBundle(fileManager: fileManager) else {
        throw KagiError.invalidInput("The IPA does not contain a Payload application bundle.")
    }
    let slimmingReport = try slimmer.apply(
        to: appBundleURL,
        customBundleIdentifier: inputs.configuration.customBundleIdentifier,
        options: inputs.configuration.slimmingOptions,
        fileManager: fileManager
    )
    let report = try validatePreflightBundle(
        appBundleURL,
        inputs: inputs,
        slimmingReport: slimmingReport,
        validator: validator
    )
    try CertificateSigningService.applyBundleCustomizations(
        to: appBundleURL,
        configuration: inputs.configuration,
        fileManager: fileManager
    )
    _ = try tweakService.injectIntoAppBundle(inputs.configuration.tweaks, at: appBundleURL)
    return report
}

private func validatePreflightBundle(
    _ appBundleURL: URL,
    inputs: SigningPreflightInputs,
    slimmingReport: IPASlimmingReport,
    validator: PreSignValidator
) throws -> PreSignValidationReport {
    var report = try validator.validate(
        appBundleURL: appBundleURL,
        hostOSVersion: inputs.hostOSVersion,
        deviceUDID: inputs.deviceUDID,
        mobileProvisionData: inputs.mobileProvisionData,
        certificateExpirationDate: inputs.certificateExpirationDate,
        revocationStatus: inputs.revocationStatus,
        customEntitlementsXML: inputs.configuration.customEntitlementsXML,
        selectedAppGroups: inputs.configuration.selectedAppGroups,
        extensionProfileData: inputs.extensionProfileData,
        strippedExtensionIdentifiers: inputs.configuration.strippedExtensionIdentifiers,
        removeUncoveredExtensions: inputs.configuration.removeUncoveredExtensions,
        originalBundleIdentifier: slimmingReport.originalBundleIdentifier,
        effectiveBundleIdentifier: slimmingReport.effectiveBundleIdentifier,
        signingCertificateDER: inputs.p12Data.flatMap {
            OCSPRevocationChecker.extractCertificatesFromPKCS12(
                data: $0,
                password: inputs.p12Password
            )?.leaf
        }
    )
    guard let plannedMinimumOS = inputs.configuration.minimumOSVersionOverride else { return report }
    report.issues = report.issues.map { issue in
        guard issue.code == .minimumOSIncompatible else { return issue }
        return PreSignIssue(
            severity: .warning,
            code: issue.code,
            message: "The planned iOS \(plannedMinimumOS) compatibility patch addresses: " + issue.message
        )
    }
    return report
}
