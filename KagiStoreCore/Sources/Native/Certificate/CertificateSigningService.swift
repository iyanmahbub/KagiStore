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

struct SigningRequest {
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

struct SigningWorkspace {
    let workDirectory: URL
    let extractedDirectory: URL
    let appBundleURL: URL
    let fileManager: FileManager
}

struct SigningPreparation {
    let p12Certificates: (leaf: Data, chain: [Data])?
    let certificateSummary: X509CertificateSummary?
    let slimReport: IPASlimmingReport
    let validation: PreSignValidationReport
    let injectedTweaks: [String]
}

struct SigningCredentials {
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
    let preSignValidator: PreSignValidator
    let ipaSlimmer: IPASlimmer
    let tweakService: TweakLibraryService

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
    public func signIPA( // swiftlint:disable:this function_body_length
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
            let expectedRetainedExtensionIdentifiers = try SignedBundlePostconditionVerifier
                .expectedRetainedExtensionIdentifiers(
                appBundleURL: workspace.appBundleURL,
                mainProfileData: request.mobileProvisionData,
                extensionProfiles: request.configuration.extensionProfiles,
                strippedExtensionIdentifiers: request.configuration.strippedExtensionIdentifiers,
                removeUncoveredExtensions: request.configuration.removeUncoveredExtensions,
                originalBundleIdentifier: preparation.slimReport.originalBundleIdentifier,
                effectiveBundleIdentifier: preparation.slimReport.effectiveBundleIdentifier,
                deviceUDID: request.deviceUDID,
                signingCertificateDER: preparation.p12Certificates?.leaf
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

            currentStage = "post-sign-verification"
            await recordSigningStage(
                currentStage,
                stage: "started",
                severity: .trace,
                summary: "Verifying embedded profiles, bundle IDs, developer teams, certificate authorization, "
                    + "profile-derived entitlements, and extension preservation."
            )
            try SignedBundlePostconditionVerifier.verify(
                appBundleURL: workspace.appBundleURL,
                mainProfileData: request.mobileProvisionData,
                expectedBundleIdentifier: preparation.slimReport.effectiveBundleIdentifier,
                expectedRetainedExtensionIdentifiers: expectedRetainedExtensionIdentifiers,
                extensionProfiles: request.configuration.extensionProfiles,
                strippedExtensionIdentifiers: request.configuration.strippedExtensionIdentifiers,
                removeUncoveredExtensions: request.configuration.removeUncoveredExtensions,
                originalBundleIdentifier: preparation.slimReport.originalBundleIdentifier,
                effectiveBundleIdentifier: preparation.slimReport.effectiveBundleIdentifier,
                deviceUDID: request.deviceUDID,
                signingCertificateDER: preparation.p12Certificates?.leaf,
                customEntitlementsXML: request.configuration.customEntitlementsXML,
                selectedAppGroups: request.configuration.selectedAppGroups
            )
            await recordSigningStage(
                currentStage,
                stage: "completed",
                severity: .info,
                summary: "Embedded provisioning profiles and bundle identities verified."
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
            do {
                try await CoreSigningIntegrityVerifier.verifyIPA(at: artifact.signedIPAURL)
            } catch {
                try? workspace.fileManager.removeItem(at: artifact.signedIPAURL)
                throw error
            }
            let outputBytes = (try? artifact.signedIPAURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            await recordSigningStage(
                currentStage,
                stage: "completed",
                severity: .info,
                summary: "Signed archive created; resource seals and CodeDirectory hashes verified.",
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
