// Copyright (c) KagiStore. All rights reserved.

import CZsignEngine
import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO
import Storage

extension CertificateSigningService {
    func recordSigningStage(
        _ operation: String,
        stage: String,
        severity: DiagnosticSeverity,
        summary: String,
        errorCode: String? = nil,
        technicalDetail: String? = nil,
        state: [String: String] = [:],
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) async {
        await DiagnosticLogger.shared.record(
            domain: .library,
            operation: "signing",
            stage: "\(operation).\(stage)",
            severity: severity,
            engineUsed: "Standard",
            errorCode: errorCode,
            humanSummary: summary,
            technicalDetail: technicalDetail,
            state: state,
            file: file,
            function: function,
            line: line
        )
    }

    static func elapsedMilliseconds(
        since start: ContinuousClock.Instant,
        clock: ContinuousClock
    ) -> String {
        let components = start.duration(to: clock.now).components
        let milliseconds = components.seconds * 1_000
            + components.attoseconds / 1_000_000_000_000_000
        return String(milliseconds)
    }

    func makeWorkspace(for archiveURL: URL) async throws -> SigningWorkspace {
        try await auditSourceArchive(archiveURL)
        return try await extractSourceArchive(archiveURL)
    }

    private func auditSourceArchive(_ archiveURL: URL) async throws {
        let clock = ContinuousClock()
        let start = clock.now
        await recordSigningStage(
            "archive-validation",
            stage: "started",
            severity: .trace,
            summary: "Auditing archive structure."
        )
        let audit = try SignedArchiveAuditor().audit(archiveURL: archiveURL)
        let archiveSize = (try? archiveURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        await recordSigningStage(
            "archive-validation",
            stage: "completed",
            severity: .info,
            summary: "Archive structure audit completed.",
            state: [
                "byteCount": String(archiveSize),
                "durationMilliseconds": Self.elapsedMilliseconds(since: start, clock: clock)
            ]
        )
        guard audit.isStructurallyValid else {
            throw KagiError.invalidInput(audit.findings.first(where: { $0.severity == .error })?.message
                ?? "The source IPA failed structural audit.")
        }
    }

    private func extractSourceArchive(_ archiveURL: URL) async throws -> SigningWorkspace {
        let fileManager = FileManager.default
        let workDirectory = fileManager.temporaryDirectory.appendingPathComponent(
            "KagiSign-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        let extractedDirectory = workDirectory.appendingPathComponent("extracted", isDirectory: true)
        let clock = ContinuousClock()
        let start = clock.now
        await recordSigningStage(
            "ipa-unzip",
            stage: "started",
            severity: .trace,
            summary: "Extracting archive payload."
        )
        do {
            try ZipArchiveService.extractArchive(at: archiveURL, to: extractedDirectory, fileManager: fileManager)
        } catch {
            let nsError = error as NSError
            await recordSigningStage(
                "ipa-unzip",
                stage: "failed",
                severity: .error,
                summary: "Archive extraction failed.",
                errorCode: "\(nsError.domain):\(nsError.code)",
                technicalDetail: error.localizedDescription
            )
            throw error
        }
        await recordSigningStage(
            "ipa-unzip",
            stage: "completed",
            severity: .info,
            summary: "Archive extraction completed.",
            state: ["durationMilliseconds": Self.elapsedMilliseconds(since: start, clock: clock)]
        )
        guard let appBundleURL = extractedDirectory.firstPayloadAppBundle(fileManager: fileManager) else {
            throw KagiError.invalidInput("The IPA archive does not contain a Payload/*.app bundle.")
        }
        return SigningWorkspace(
            workDirectory: workDirectory,
            extractedDirectory: extractedDirectory,
            appBundleURL: appBundleURL,
            fileManager: fileManager
        )
    }

    func prepareSigning(
        _ request: SigningRequest,
        in workspace: SigningWorkspace
    ) async throws -> SigningPreparation {
        let p12Certificates = OCSPRevocationChecker.extractCertificatesFromPKCS12(
            data: request.p12Data,
            password: request.p12Password
        )
        let certificateSummary = p12Certificates.flatMap {
            try? OCSPRevocationChecker.parseCertificate(der: $0.leaf)
        }
        let slimReport = try ipaSlimmer.apply(
            to: workspace.appBundleURL,
            customBundleIdentifier: request.configuration.customBundleIdentifier,
            options: request.configuration.slimmingOptions,
            fileManager: workspace.fileManager
        )
        let validation = try await validateAndRecord(
            request,
            workspace: workspace,
            certificateSummary: certificateSummary,
            p12Certificates: p12Certificates,
            slimmingReport: slimReport
        )
        let injectedTweaks = try await patchAndRecord(request, in: workspace)
        return SigningPreparation(
            p12Certificates: p12Certificates,
            certificateSummary: certificateSummary,
            slimReport: slimReport,
            validation: validation,
            injectedTweaks: injectedTweaks
        )
    }

    private func validateAndRecord(
        _ request: SigningRequest,
        workspace: SigningWorkspace,
        certificateSummary: X509CertificateSummary?,
        p12Certificates: (leaf: Data, chain: [Data])?,
        slimmingReport: IPASlimmingReport
    ) async throws -> PreSignValidationReport {
        let clock = ContinuousClock()
        let start = clock.now
        await recordSigningStage(
            "pre-flight-validation",
            stage: "started",
            severity: .trace,
            summary: "Checking signing profile, bundle capabilities, and device compatibility."
        )
        let validation = try validateSigningRequest(
            request,
            in: workspace,
            certificateSummary: certificateSummary,
            p12Certificates: p12Certificates,
            slimmingReport: slimmingReport
        )
        await recordSigningStage(
            "pre-flight-validation",
            stage: "completed",
            severity: .info,
            summary: "Signing pre-flight validation completed.",
            state: [
                "issueCount": String(validation.issues.count),
                "durationMilliseconds": Self.elapsedMilliseconds(since: start, clock: clock)
            ]
        )
        return validation
    }

    private func patchAndRecord(
        _ request: SigningRequest,
        in workspace: SigningWorkspace
    ) async throws -> [String] {
        let clock = ContinuousClock()
        let start = clock.now
        await recordSigningStage(
            "bundle-patch-and-injection",
            stage: "started",
            severity: .trace,
            summary: "Applying requested bundle changes and tweak injection."
        )
        try Self.applyBundleCustomizations(
            to: workspace.appBundleURL,
            configuration: request.configuration,
            fileManager: workspace.fileManager
        )
        let injectedTweaks = try tweakService.injectIntoAppBundle(
            request.configuration.tweaks,
            at: workspace.appBundleURL
        )
        await recordSigningStage(
            "bundle-patch-and-injection",
            stage: "completed",
            severity: .info,
            summary: "Bundle changes and tweak injection completed.",
            state: [
                "tweakCount": String(injectedTweaks.count),
                "durationMilliseconds": Self.elapsedMilliseconds(since: start, clock: clock)
            ]
        )
        return injectedTweaks
    }

    func validateSigningRequest(
        _ request: SigningRequest,
        in workspace: SigningWorkspace,
        certificateSummary: X509CertificateSummary?,
        p12Certificates: (leaf: Data, chain: [Data])?,
        slimmingReport: IPASlimmingReport
    ) throws -> PreSignValidationReport {
        var extensionProfileData: [String: Data] = [:]
        for assignment in request.configuration.extensionProfiles {
            extensionProfileData[assignment.extensionIdentifier] = try Data(
                contentsOf: assignment.mobileProvisionURL
            )
        }
        let validation = try preSignValidator.validate(
            appBundleURL: workspace.appBundleURL,
            hostOSVersion: request.hostOSVersion,
            deviceUDID: request.deviceUDID,
            mobileProvisionData: request.mobileProvisionData,
            certificateExpirationDate: certificateSummary?.notAfter,
            revocationStatus: request.revocationStatus,
            customEntitlementsXML: request.configuration.customEntitlementsXML,
            selectedAppGroups: request.configuration.selectedAppGroups,
            minimumOSVersionOverride: request.configuration.minimumOSVersionOverride,
            extensionProfileData: extensionProfileData,
            strippedExtensionIdentifiers: request.configuration.strippedExtensionIdentifiers,
            removeUncoveredExtensions: request.configuration.removeUncoveredExtensions,
            originalBundleIdentifier: slimmingReport.originalBundleIdentifier,
            effectiveBundleIdentifier: slimmingReport.effectiveBundleIdentifier,
            signingCertificateDER: p12Certificates?.leaf
        )
        if let blockingError = validation.issues.first(where: { $0.severity == .error }) {
            throw KagiError.invalidInput(blockingError.message)
        }
        if let p12Certificates {
            try SigningEntitlements.validateCertificate(
                p12Certificates.leaf,
                against: request.mobileProvisionData
            )
        }
        return validation
    }

    func writeSigningCredentials(
        for request: SigningRequest,
        preparation: SigningPreparation,
        in workspace: SigningWorkspace
    ) throws -> SigningCredentials {
        let directory = workspace.workDirectory.appendingPathComponent("credentials", isDirectory: true)
        try workspace.fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let p12URL = directory.appendingPathComponent("identity.p12")
        let profileURL = directory.appendingPathComponent("profile.mobileprovision")
        try request.p12Data.write(to: p12URL, options: .atomic)
        try workspace.fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p12URL.path)
        try request.mobileProvisionData.write(to: profileURL, options: .atomic)

        let entitlementsURL = directory.appendingPathComponent("resolved.entitlements")
        let entitlementsData = try SigningEntitlements.data(
            profileData: request.mobileProvisionData,
            customEntitlementsXML: request.configuration.customEntitlementsXML,
            bundleIdentifier: preparation.slimReport.effectiveBundleIdentifier,
            selectedAppGroups: request.configuration.selectedAppGroups
        )
        try entitlementsData.write(to: entitlementsURL, options: .atomic)
        return SigningCredentials(
            directory: directory,
            p12URL: p12URL,
            profileURL: profileURL,
            entitlementsURL: entitlementsURL
        )
    }

    func signExtensions(
        for request: SigningRequest,
        preparation: SigningPreparation,
        credentials: SigningCredentials,
        in workspace: SigningWorkspace
    ) throws {
        let context = ExtensionSigningContext(
            p12URL: credentials.p12URL,
            p12Password: request.p12Password,
            mainProvisionData: request.mobileProvisionData,
            extensionProfiles: request.configuration.extensionProfiles,
            strippedExtensionIdentifiers: request.configuration.strippedExtensionIdentifiers,
            removeUncoveredExtensions: request.configuration.removeUncoveredExtensions,
            originalBundleIdentifier: preparation.slimReport.originalBundleIdentifier,
            effectiveBundleIdentifier: preparation.slimReport.effectiveBundleIdentifier,
            deviceUDID: request.deviceUDID,
            p12Certificates: preparation.p12Certificates,
            workDirectory: credentials.directory,
            fileManager: workspace.fileManager
        )
        try signOrFilterAppExtensions(in: workspace.appBundleURL, context: context)
    }

    func signRootBundle(
        _ request: SigningRequest,
        preparation: SigningPreparation,
        credentials: SigningCredentials,
        in workspace: SigningWorkspace
    ) throws {
        let signed = zsignExecutor.signBundle(
            appPath: workspace.appBundleURL.path,
            provisionPath: credentials.profileURL.path,
            p12Path: credentials.p12URL.path,
            p12Password: request.p12Password,
            entitlementsPath: credentials.entitlementsURL.path,
            customIdentifier: preparation.slimReport.effectiveBundleIdentifier,
            customDisplayName: request.configuration.customDisplayName ?? "",
            customVersion: request.configuration.customVersion ?? "",
            adhoc: false,
            removeProvision: false
        )
        guard signed else {
            throw KagiError.invalidInput(
                "Code signing failed while sealing \(workspace.appBundleURL.lastPathComponent)."
            )
        }
    }

    func createSignedArtifact(
        _ request: SigningRequest,
        preparation: SigningPreparation,
        in workspace: SigningWorkspace
    ) throws -> SignedArchiveArtifact {
        let infoURL = workspace.appBundleURL.appendingPathComponent("Info.plist")
        let finalInfoData = try Data(contentsOf: infoURL)
        let finalInfo = (try PropertyListSerialization.propertyList(
            from: finalInfoData,
            format: nil
        ) as? [String: Any]) ?? [:]
        let finalDisplayName = (finalInfo["CFBundleDisplayName"] as? String)
            ?? (finalInfo["CFBundleName"] as? String)
            ?? preparation.validation.displayName
        let finalVersion = (finalInfo["CFBundleShortVersionString"] as? String)
            ?? preparation.validation.version
        let finalBuildNumber = finalInfo["CFBundleVersion"] as? String ?? preparation.validation.buildNumber

        let destinationDirectory = request.outputDirectory ?? workspace.fileManager.temporaryDirectory
        try workspace.fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let safeStem = finalDisplayName
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let outputStem = safeStem.isEmpty ? "SignedApp" : safeStem
        let runSuffix = UUID().uuidString.prefix(6)
        let outputName = "\(outputStem)-\(finalVersion)-\(runSuffix).ipa"
        let signedIPAURL = destinationDirectory.appendingPathComponent(outputName)
        try ZipArchiveService.createArchive(
            from: workspace.extractedDirectory,
            to: signedIPAURL,
            fileManager: workspace.fileManager
        )

        let profileExpiry = preparation.validation.udidMatch?.expirationDate
        let certificateExpiry = preparation.certificateSummary?.notAfter
        let effectiveExpiration: Date?
        if let profileExpiry, let certificateExpiry {
            effectiveExpiration = min(profileExpiry, certificateExpiry)
        } else {
            effectiveExpiration = profileExpiry ?? certificateExpiry
        }
        return SignedArchiveArtifact(
            signedIPAURL: signedIPAURL,
            bundleIdentifier: preparation.slimReport.effectiveBundleIdentifier,
            displayName: finalDisplayName,
            version: finalVersion,
            buildNumber: finalBuildNumber,
            signingIdentityName: preparation.certificateSummary?.commonName
                ?? preparation.validation.udidMatch?.teamName
                ?? "Developer Certificate",
            teamIdentifier: preparation.validation.udidMatch?.teamIdentifier,
            expirationDate: effectiveExpiration,
            signedViaAppleID: false,
            injectedTweakNames: preparation.injectedTweaks,
            reclaimedBytes: preparation.slimReport.reclaimedBytes
        )
    }

}
