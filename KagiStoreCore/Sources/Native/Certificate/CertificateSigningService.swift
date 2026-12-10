// Copyright (c) KagiStore. All rights reserved.

import CZsignEngine
import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO
import Storage

/// Abstraction over the native C/C++ signer so unit tests can verify bundle customization
/// and extension matching deterministically.
public protocol ZsignExecuting: Sendable {
    // The C interface exposes a fixed flat argument list; keep it at this adapter boundary.
    // swiftlint:disable:next function_parameter_count
    func signBundle(
        appPath: String,
        provisionPath: String,
        p12Path: String,
        p12Password: String,
        entitlementsPath: String,
        customIdentifier: String,
        customDisplayName: String,
        customVersion: String,
        adhoc: Bool,
        removeProvision: Bool
    ) -> Bool
}

/// Production bridge backed by the Standard native signing target.
public struct NativeZsignExecutor: ZsignExecuting {
    public init() {}

    // The C interface exposes a fixed flat argument list; keep it at this adapter boundary.
    // swiftlint:disable:next function_parameter_count
    public func signBundle(
        appPath: String,
        provisionPath: String,
        p12Path: String,
        p12Password: String,
        entitlementsPath: String,
        customIdentifier: String,
        customDisplayName: String,
        customVersion: String,
        adhoc: Bool,
        removeProvision: Bool
    ) -> Bool {
        CZsignEngineSigner.sign(
            appPath: appPath,
            provisionPath: provisionPath,
            p12Path: p12Path,
            p12Password: p12Password,
            entitlementsPath: entitlementsPath,
            customIdentifier: customIdentifier,
            customName: customDisplayName,
            customVersion: customVersion,
            adhoc: adhoc,
            removeProvision: removeProvision
        )
    }
}

private struct SigningRequest {
    let archiveURL: URL
    let p12Data: Data
    let p12Password: String
    let mobileProvisionData: Data
    let configuration: SigningConfiguration
    let hostOSVersion: String
    let deviceUDID: String?
    let revocationStatus: RevocationStatus?
    let outputDirectory: URL?
}

private struct SigningWorkspace {
    let workDirectory: URL
    let extractedDirectory: URL
    let appBundleURL: URL
    let fileManager: FileManager
}

private struct SigningPreparation {
    let p12Certificates: (leaf: Data, chain: [Data])?
    let certificateSummary: X509CertificateSummary?
    let slimReport: IPASlimmingReport
    let validation: PreSignValidationReport
    let injectedTweaks: [String]
}

private struct SigningCredentials {
    let directory: URL
    let p12URL: URL
    let profileURL: URL
    let entitlementsURL: URL
}

struct ExtensionSigningContext {
    let p12URL: URL
    let p12Password: String
    let mainProvisionData: Data
    let extensionProfiles: [ExtensionProvisioningAssignment]
    let strippedExtensionIdentifiers: [String]
    let removeUncoveredExtensions: Bool
    let originalBundleIdentifier: String
    let effectiveBundleIdentifier: String
    let deviceUDID: String?
    let p12Certificates: (leaf: Data, chain: [Data])?
    let workDirectory: URL
    let fileManager: FileManager
}

/// Signs `.ipa` archives and staged `.app` bundles using a `.p12` certificate and
/// `.mobileprovision` profile via the Standard native signing target.
public struct CertificateSigningService: SigningEngine.Service, Sendable {
    let zsignExecutor: any ZsignExecuting
    private let preSignValidator: PreSignValidator
    private let ipaSlimmer: IPASlimmer
    private let tweakService: TweakLibraryService

    public init(
        zsignExecutor: any ZsignExecuting = NativeZsignExecutor(),
        preSignValidator: PreSignValidator = PreSignValidator(),
        ipaSlimmer: IPASlimmer = IPASlimmer(),
        tweakService: TweakLibraryService = TweakLibraryService()
    ) {
        self.zsignExecutor = zsignExecutor
        self.preSignValidator = preSignValidator
        self.ipaSlimmer = ipaSlimmer
        self.tweakService = tweakService
    }

    public func start() async throws {}

    /// Signs an `.ipa` archive with certificate credentials and provisioning profiles.
    /// Tweaks, slimming, and bundle customizations are applied before signing.
    public func signIPA(
        archiveURL: URL,
        p12Data: Data,
        p12Password: String,
        mobileProvisionData: Data,
        configuration: SigningConfiguration = SigningConfiguration(),
        hostOSVersion: String = "18.0",
        deviceUDID: String? = nil,
        revocationStatus: RevocationStatus? = nil,
        outputDirectory: URL? = nil
    ) async throws -> SignedArchiveArtifact {
        let request = SigningRequest(
            archiveURL: archiveURL,
            p12Data: p12Data,
            p12Password: p12Password,
            mobileProvisionData: mobileProvisionData,
            configuration: configuration,
            hostOSVersion: hostOSVersion,
            deviceUDID: deviceUDID,
            revocationStatus: revocationStatus,
            outputDirectory: outputDirectory
        )
        let clock = ContinuousClock()
        let archiveStart = clock.now
        var currentStage = "archive-validation"
        await recordSigningStage(currentStage, stage: "started", severity: .info, summary: "Validating source archive.")
        do {
            let workspace = try await makeWorkspace(for: request.archiveURL)
            defer { try? workspace.fileManager.removeItem(at: workspace.workDirectory) }
            await recordSigningStage(
                currentStage,
                stage: "completed",
                severity: .info,
                summary: "Archive validated and unpacked.",
                state: ["durationMilliseconds": Self.elapsedMilliseconds(since: archiveStart, clock: clock)]
            )

            currentStage = "signing-preflight-and-patch"
            let stageStart = clock.now
            await recordSigningStage(
                currentStage,
                stage: "started",
                severity: .trace,
                summary: "Preparing signing inputs."
            )
            let preparation = try await prepareSigning(request, in: workspace)
            let credentials = try writeSigningCredentials(for: request, preparation: preparation, in: workspace)
            await recordSigningStage(
                currentStage,
                stage: "completed",
                severity: .info,
                summary: "Pre-flight checks and bundle preparation completed.",
                state: [
                    "durationMilliseconds": Self.elapsedMilliseconds(since: stageStart, clock: clock),
                    "tweakCount": String(preparation.injectedTweaks.count)
                ]
            )

            currentStage = "extension-signing"
            let extensionStart = clock.now
            await recordSigningStage(
                currentStage,
                stage: "started",
                severity: .trace,
                summary: "Signing app extensions."
            )
            try signExtensions(for: request, preparation: preparation, credentials: credentials, in: workspace)
            await recordSigningStage(
                currentStage,
                stage: "completed",
                severity: .info,
                summary: "App extension signing completed.",
                state: ["durationMilliseconds": Self.elapsedMilliseconds(since: extensionStart, clock: clock)]
            )

            currentStage = "code-signature"
            let signatureStart = clock.now
            await recordSigningStage(
                currentStage,
                stage: "started",
                severity: .trace,
                summary: "Applying code signature."
            )
            try signRootBundle(request, preparation: preparation, credentials: credentials, in: workspace)
            await recordSigningStage(
                currentStage,
                stage: "completed",
                severity: .info,
                summary: "Main application signature completed.",
                state: ["durationMilliseconds": Self.elapsedMilliseconds(since: signatureStart, clock: clock)]
            )

            currentStage = "archive-repack"
            let repackStart = clock.now
            await recordSigningStage(
                currentStage,
                stage: "started",
                severity: .trace,
                summary: "Repacking signed archive."
            )
            let artifact = try createSignedArtifact(request, preparation: preparation, in: workspace)
            let outputBytes = (try? artifact.signedIPAURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            await recordSigningStage(
                currentStage,
                stage: "completed",
                severity: .info,
                summary: "Signed archive created.",
                state: [
                    "durationMilliseconds": Self.elapsedMilliseconds(since: repackStart, clock: clock),
                    "byteCount": String(outputBytes)
                ]
            )
            return artifact
        } catch {
            let nsError = error as NSError
            await recordSigningStage(
                currentStage,
                stage: "failed",
                severity: .error,
                summary: "Signing operation failed.",
                errorCode: "\(nsError.domain):\(nsError.code)",
                technicalDetail: error.localizedDescription
            )
            throw error
        }
    }
}

private extension CertificateSigningService {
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

    private func makeWorkspace(for archiveURL: URL) async throws -> SigningWorkspace {
        let clock = ContinuousClock()
        let auditStart = clock.now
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
                "durationMilliseconds": Self.elapsedMilliseconds(since: auditStart, clock: clock)
            ]
        )
        guard audit.isStructurallyValid else {
            throw KagiError.invalidInput(audit.findings.first(where: { $0.severity == .error })?.message
                ?? "The source IPA failed structural audit.")
        }
        let fileManager = FileManager.default
        let workDirectory = fileManager.temporaryDirectory.appendingPathComponent(
            "KagiSign-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        let extractedDirectory = workDirectory.appendingPathComponent("extracted", isDirectory: true)
        let extractionStart = clock.now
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
            state: ["durationMilliseconds": Self.elapsedMilliseconds(since: extractionStart, clock: clock)]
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

    private func prepareSigning(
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
        let clock = ContinuousClock()
        let validationStart = clock.now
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
            slimmingReport: slimReport
        )
        await recordSigningStage(
            "pre-flight-validation",
            stage: "completed",
            severity: .info,
            summary: "Signing pre-flight validation completed.",
            state: [
                "issueCount": String(validation.issues.count),
                "durationMilliseconds": Self.elapsedMilliseconds(since: validationStart, clock: clock)
            ]
        )

        let patchStart = clock.now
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
                "durationMilliseconds": Self.elapsedMilliseconds(since: patchStart, clock: clock)
            ]
        )
        return SigningPreparation(
            p12Certificates: p12Certificates,
            certificateSummary: certificateSummary,
            slimReport: slimReport,
            validation: validation,
            injectedTweaks: injectedTweaks
        )
    }

    private func validateSigningRequest(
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

    private func writeSigningCredentials(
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

    private func signExtensions(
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

    private func signRootBundle(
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

    private func createSignedArtifact(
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
