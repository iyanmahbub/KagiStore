// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO
import Signing
import SigningModels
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
    func startPreflight() {
        guard !isSigning, !isPreflighting else { return }
        preflightTask?.cancel()
        preflightTask = Task { @MainActor in await runPreflight() }
    }

    @MainActor
    func runPreflight() async {
        guard !Task.isCancelled, !isSigning, !isPreflighting else { return }
        SigningSheetPresentationTrace.record("preflight-start", appID: app.id)
        isPreflighting = true
        preflightErrorMessage = nil
        preflightEstimatedDuration = nil
        errorMessage = nil
        if let signingArchiveSizeBytes, signingArchiveSizeBytes >= 0 {
            preflightEstimatedDuration = SigningDurationEstimator.displayEstimate(
                forByteCount: UInt64(signingArchiveSizeBytes)
            )
        }
        defer {
            isPreflighting = false
            SigningSheetPresentationTrace.record("preflight-end", appID: app.id)
        }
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
            guard !Task.isCancelled else { return }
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
            guard !Task.isCancelled else { return }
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
        guard let sourceArchive = resolvedSigningArchiveURL else {
            throw KagiError.invalidInput("Source .ipa file could not be found in local storage.")
        }
        let archiveAuditTask = Task.detached(priority: .userInitiated) {
            let audit = try SignedArchiveAuditor().audit(archiveURL: sourceArchive)
            try validateArchiveCaseCollisions(at: sourceArchive)
            return audit
        }
        let archiveAudit = try await withTaskCancellationHandler {
            try await archiveAuditTask.value
        } onCancel: {
            archiveAuditTask.cancel()
        }
        guard archiveAudit.isStructurallyValid else {
            let message = archiveAudit.findings.first(where: { $0.severity == .error })?.message
                ?? "The source IPA failed structural audit."
            throw KagiError.invalidInput(message)
        }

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
        let archiveInspectionTask = Task.detached(priority: .userInitiated) {
            try auditPreflightArchive(
                inputs,
                validator: validator,
                slimmer: slimmer,
                tweakService: tweakService
            )
        }
        return try await withTaskCancellationHandler {
            try await archiveInspectionTask.value
        } onCancel: {
            archiveInspectionTask.cancel()
        }
    }

    @MainActor
    private func makePreflightInputs(
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> SigningPreflightInputs {
        let credentials = try await preflightSigningCredentials()
        let profileReadTask = Task.detached(priority: .userInitiated) {
            var dataByIdentifier: [String: Data] = [:]
            for assignment in configuration.extensionProfiles {
                try Task.checkCancellation()
                dataByIdentifier[assignment.extensionIdentifier] = try Data(
                    contentsOf: assignment.mobileProvisionURL
                )
            }
            return dataByIdentifier
        }
        let extensionProfileData = try await withTaskCancellationHandler {
            try await profileReadTask.value
        } onCancel: {
            profileReadTask.cancel()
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
        let extensionIdentifiers = embeddedExtensionIdentifiers
        let eligibleProfileIDs = Set(extensionProfileCandidates.map(\.id))
        let vault = container.vault
        let stagingTask = Task.detached(priority: .userInitiated) {
            try await ExtensionProfileAssignmentStager.stage(
                selectedProfileIDs: selectedProfiles,
                extensionIdentifiers: extensionIdentifiers,
                eligibleProfileIDs: eligibleProfileIDs,
                vault: vault
            )
        }
        let staged = try await withTaskCancellationHandler {
            try await stagingTask.value
        } onCancel: {
            stagingTask.cancel()
        }
        guard !Task.isCancelled else {
            if let directory = staged.directory {
                Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: directory) }
            }
            throw CancellationError()
        }
        return staged
    }

    func removeStagedExtensionProfiles(_ staged: StagedExtensionProfileAssignments) {
        guard let directory = staged.directory else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

}

private func validateArchiveCaseCollisions(at archiveURL: URL) throws {
    let entries = try ZipArchiveService.listEntriesStreaming(at: archiveURL)
    var seen = Set<String>()
    for entry in entries {
        try Task.checkCancellation()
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
    try Task.checkCancellation()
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
    try Task.checkCancellation()
    guard let appBundleURL = extractedDirectory.firstPayloadAppBundle(fileManager: fileManager) else {
        throw KagiError.invalidInput("The IPA does not contain a Payload application bundle.")
    }
    let slimmingReport = try slimmer.apply(
        to: appBundleURL,
        customBundleIdentifier: inputs.configuration.customBundleIdentifier,
        options: inputs.configuration.slimmingOptions,
        fileManager: fileManager
    )
    try Task.checkCancellation()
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
