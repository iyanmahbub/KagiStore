//
//  CoreSigningExecutor.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Core-owned staged signing executor.
///
/// This executor is intentionally separate from NativeSigner and
/// StandardSigner. It composes KagiStore archive, package-edit, injection,
/// profile, Mach-O, CMS and verification primitives under a CoreSigningPlan.
/// The cryptographic primitives are shared; the orchestration and preflight
/// policy are owned by Core.
struct CoreSigningExecutor: Sendable {
    private static let log = StoreLog.shared

    init() {}

    func sign(_ request: SigningRequest, plan: CoreSigningPlan) async throws -> SigningResult {
        #if canImport(Security)
            let startedAt = Date()

            var journal = CoreSigningExecutionJournal(plan: plan)
            let workspace = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-core-\(UUID().uuidString)", isDirectory: true)
            let outputWasPresent = FileManager.default.fileExists(atPath: request.outputURL.path)
            journal.recordArtifact(
                workspace, role: "Core temporary workspace")
            journal.recordArtifact(
                request.outputURL,
                role: "signed output destination",
                state: outputWasPresent ? .preserved : .planned)
            do {
                journal.begin(.inspect)
                try Task.checkCancellation()

                // Recheck the inspected input before opening the archive.
                let currentAttributes = try FileManager.default.attributesOfItem(
                    atPath: request.inputURL.path)
                guard (currentAttributes[.size] as? NSNumber)?.int64Value == plan.inputByteCount else {
                    throw StoreError.signingFailed(
                        "The input package size changed after Core completed its preflight plan.")
                }
                let currentDigest = try InstallPipeline.artifactSHA256(at: request.inputURL).lowercased()
                guard currentDigest == plan.inputSHA256 else {
                    throw StoreError.signingFailed(
                        "The input package contents changed after Core completed its preflight plan.")
                }
                try Task.checkCancellation()
                let archive = try FileBackedZipArchiveReader(contentsOf: request.inputURL)
                let inspector = IPAInspector()
                let appInfo = try inspector.inspect(contentsOf: request.inputURL)
                guard appInfo.bundleIdentifier == plan.inputBundleIdentifier else {
                    throw StoreError.signingFailed(
                        "The inspected bundle identifier changed after Core completed its preflight plan.")
                }
                journal.complete(.inspect, detail: appInfo.bundleIdentifier)
                journal.begin(.validateIdentity)
                guard request.identity.isValid() else {
                    throw StoreError.signingFailed("The signing certificate is outside its validity period or has incomplete validity dates.")
                }
                guard request.profile.isValid() else {
                    throw StoreError.profileExpired
                }
                journal.complete(.validateIdentity)
                journal.begin(.reconcileProfiles)
                // CMS trust, identity-team agreement, main bundle coverage, and an
                // exact dedicated profile for each extension are acceptance gates.
                try SigningEligibility.validate(
                    identity: request.identity,
                    profile: request.profile,
                    revocationStatus: request.revocationStatus,
                    appInfo: appInfo,
                    extensionProfiles: request.extensionProfiles,
                    deviceUDID: request.deviceUDID,
                    profileAssignments: request.profileAssignments,
                    edits: request.edits,
                    requestedEntitlements: try request.entitlementOverrides.propertyListValues(),
                    increaseMemoryLimit: request.increaseMemoryLimit,
                    appGroups: request.appGroups)
                journal.complete(.reconcileProfiles)

                    request.report(.unpacking, 0.0, detail: "Core execution plan accepted · \(plan.stages.count) planned stages")
                    try archive.extract(prefix: "Payload/", to: workspace)
                    journal.updateArtifact(
                        workspace, role: "Core temporary workspace", state: .created)
                    let digestAfterExtraction = try InstallPipeline.artifactSHA256(
                        at: request.inputURL).lowercased()
                    guard digestAfterExtraction == plan.inputSHA256 else {
                        throw StoreError.signingFailed(
                            "The input package changed while Core was staging its archive.")
                    }
                    request.report(.preparing, 0.2)
                    let appDirectory = workspace.appendingPathComponent(
                        String(appInfo.appDirectory.dropFirst("Payload/".count)), isDirectory: true)

                    // Modify: metadata edits, then injection — both land before
                    // anything is hashed.
                    var signedIdentifier = appInfo.bundleIdentifier
                    if let edits = request.edits, !edits.isEmpty {
                        journal.begin(.preparePackageEdits)
                        do {
                            signedIdentifier = try PackageEditor().apply(edits, to: appDirectory)
                            journal.complete(.preparePackageEdits)
                        } catch {
                            throw StoreError.signingFailed("package edits failed: \(error.localizedDescription)")
                        }
                    }
                    request.report(
                        .preparing, 0.23,
                        detail: request.edits?.isEmpty == false
                            ? "Package edits applied to staged copy"
                            : "No package edits requested")
                    if !request.injections.isEmpty {
                        journal.begin(.prepareInjections)
                        do {
                            let injector = PackageInjector(options: request.injectionOptions)
                            let review = try injector.review(payloads: request.injections, into: appDirectory)
                            let warningDetail: String
                            if review.dependencyWarnings.isEmpty {
                                warningDetail = "Static dependency scan found no non-system libraries; runtime compatibility is not guaranteed."
                            } else {
                                let visibleWarnings = review.dependencyWarnings.prefix(20).joined(separator: " ")
                                let omittedCount = max(0, review.dependencyWarnings.count - 20)
                                warningDetail = "Dependency/runtime compatibility is unverified: \(visibleWarnings)"
                                    + (omittedCount == 0 ? "" : " \(omittedCount) additional warning(s) omitted.")
                            }
                            request.report(.injecting, 0.25, detail: warningDetail)
                            try injector.inject(payloads: request.injections, into: appDirectory)
                            journal.complete(.prepareInjections)
                        } catch {
                            throw StoreError.signingFailed("injection failed: \(error.localizedDescription)")
                        }
                    }
                    guard BundleIdentifierPolicy.isValid(signedIdentifier) else {
                        throw StoreError.profileUnavailable(
                            "the edited bundle identifier is invalid: \(signedIdentifier)")
                    }
                    try BundleIdentifierPolicy.validateCodeDirectoryOverride(
                        request.identifierOverride, bundleIdentifier: signedIdentifier)
                    guard request.profile.isValid(),
                        request.profile.covers(bundleIdentifier: signedIdentifier),
                        request.profile.matches(teamIdentifier: request.identity.teamIdentifier ?? "")
                    else {
                        throw StoreError.profileUnavailable(
                            "the verified profile, identity team, and edited bundle identifier do not match")
                    }

                    // Validate all retained nested code identities before profile embedding.
                    try BundleSigningSupport.validateCodeBundleMetadata(
                        in: appDirectory, signedIdentifier: signedIdentifier)
                    let expectedNestedBundleIdentifiers = try BundleSigningSupport.nestedAppBundleIdentifiers(
                        in: appDirectory)
                    try SigningEligibility.validateEditedTargets(
                        appInfo: appInfo, edits: request.edits, signedIdentifier: signedIdentifier,
                        nestedIdentifiers: expectedNestedBundleIdentifiers)
                    journal.begin(.executeSigning)
                    let plannedProfileAssignments = Dictionary(
                        uniqueKeysWithValues: plan.profileAssignments.map {
                            ($0.bundleIdentifier, $0.profileUUID)
                        })
                    let embeddedProfiles = try BundleSigningSupport.embedProfiles(
                        in: appDirectory, mainProfile: request.profile,
                        extensionProfiles: request.extensionProfiles,
                        identity: request.identity, deviceUDID: request.deviceUDID,
                        profileAssignments: plannedProfileAssignments)

                    // Sign every Mach-O image.
                    let images = try BundleSigningSupport.collectMachOImages(in: workspace)
                    guard !images.isEmpty else {
                        throw StoreError.signingFailed("No Mach-O images found in the package.")
                    }

                    let signedCount = try BundleSigningSupport.signImages(
                        workspace: workspace, appDirectory: appDirectory, appInfo: appInfo,
                        signedIdentifier: signedIdentifier, profile: request.profile,
                        request: request)
                    let warnings = try SigningWarnings.collect(for: request)
                    journal.complete(.executeSigning, detail: "\(signedCount) Mach-O image(s)")

                    // Repack.
                    try Task.checkCancellation()
                    request.report(.repacking, 0.9)
                    journal.begin(.verifyOutput)
                    var writer = ZipArchiveWriter()
                    try writer.addDirectory(workspace)
                    try await SigningOutput.stageAndCommit(to: request.outputURL) { stagedOutput in
                        try writer.write(to: stagedOutput)
                        do {
                            try FileManager.default.removeItem(at: workspace)
                        } catch {
                            throw StoreError.signingFailed(
                                "Could not clean the staged signing workspace: \(error.localizedDescription)")
                        }
                        try Task.checkCancellation()

                        // Verify staged bytes before replacing any existing output.
                        try StructuralVerifier.verify(
                            outputURL: stagedOutput,
                            expectedIdentifier: signedIdentifier,
                            expectedImageCount: signedCount,
                            expectedNestedBundleIdentifiers: expectedNestedBundleIdentifiers,
                            expectedEmbeddedProfiles: embeddedProfiles,
                            expectedIdentityCertificateDER: request.identity.certificateDER,
                            expectedTeamIdentifier: request.identity.teamIdentifier,
                            expectedDeviceUDID: request.deviceUDID)
                        do {
                            try SignatureVerifier.verify(
                                outputURL: stagedOutput,
                                expectedCertificateDER: request.identity.certificateDER,
                                cancellationCheck: { try Task.checkCancellation() })
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            throw StoreError.signingFailed(
                                "Deep signature verification failed: \(error.localizedDescription)")
                        }
                    }

                    journal.complete(.verifyOutput, detail: "Structural and deep signature verification passed")
                    journal.updateArtifact(
                        workspace, role: "Core temporary workspace", state: .removed)
                    journal.updateArtifact(
                        request.outputURL, role: "signed output destination", state: .committed)
                    Self.log.info(
                        "signing",
                        "Core signer signed \(appInfo.displayName) with \(signedCount) images; \(journal.summary)")
                    return SigningResult(
                        outputURL: request.outputURL,
                        bundleIdentifier: signedIdentifier,
                        signedImageCount: signedCount,
                        profileUUID: request.profile.uuid,
                        duration: Date().timeIntervalSince(startedAt),
                        warnings: warnings
                    )
            } catch {
                let operationError = error
                journal.failCurrent(with: operationError)
                if let transaction = operationError as? SigningOutput.TransactionError,
                    let recoveryURL = transaction.recoveryArtifactURL
                {
                    journal.recordArtifact(
                        recoveryURL,
                        role: "staged output recovery artifact",
                        state: .cleanupFailed,
                        detail: transaction.localizedDescription)
                }

                if FileManager.default.fileExists(atPath: workspace.path) {
                    do {
                        try FileManager.default.removeItem(at: workspace)
                        journal.updateArtifact(
                            workspace, role: "Core temporary workspace", state: .removed)
                    } catch {
                        journal.updateArtifact(
                            workspace,
                            role: "Core temporary workspace",
                            state: .cleanupFailed,
                            detail: error.localizedDescription)
                        Self.log.error(
                            "signing",
                            "Could not clean temporary signing workspace \(workspace.lastPathComponent): \(error.localizedDescription); \(journal.summary)")
                        throw StoreError.signingFailed(
                            "Core signing failed (\(operationError.localizedDescription)); workspace cleanup also failed (\(error.localizedDescription)). Recoverable workspace remains at \(workspace.path). Journal: \(journal.summary)")
                    }
                } else {
                    journal.updateArtifact(
                        workspace, role: "Core temporary workspace", state: .removed)
                }

                if FileManager.default.fileExists(atPath: request.outputURL.path) {
                    journal.updateArtifact(
                        request.outputURL,
                        role: "signed output destination",
                        state: outputWasPresent ? .preserved : .created,
                        detail: outputWasPresent
                            ? "The pre-existing destination was preserved."
                            : "The destination exists after a failed commit; inspect it before use.")
                } else {
                    journal.updateArtifact(
                        request.outputURL,
                        role: "signed output destination",
                        state: .absent,
                        detail: "No committed destination remains.")
                }
                Self.log.error(
                    "signing",
                    "Core execution failed: \(operationError.localizedDescription); \(journal.summary)")
                throw operationError
            }
        #else
            throw StoreError.signingFailed("Signing requires the platform security framework.")
        #endif
    }
}
