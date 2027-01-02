//
//  NativeSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The deep-verification signing signer.
///
/// Runs the full resigning pipeline — staging, metadata edits, tweak
/// injection, profile embedding, per-image signatures — then re-opens the
/// finished package and re-parses every signature it produced, re-hashing
/// code-directory pages against the bytes on disk before reporting success.
/// Standard shares this verifier; Native adds tweak-injection support.
public struct NativeSigner: CodeSigner {
    private static let log = StoreLog.shared

    public let id = SigningBackendSelection.native
    public let displayName = "Native"
    public let capabilities: SigningCapabilities = [
        .bundleStaging, .metadataEdits, .tweakInjection, .entitlementsRewrite,
        .profileEmbedding, .multiImageSigning, .structuralVerification,
        .deepVerification,
    ]

    public init() {}

    public func sign(_ request: SigningRequest) async throws -> SigningResult {
        #if canImport(Security)
            let startedAt = Date()

            // Validate.
            try Task.checkCancellation()
            guard request.identity.isValid() else {
                throw StoreError.signingFailed("The signing certificate is outside its validity period or has incomplete validity dates.")
            }
            guard request.profile.isValid() else {
                throw StoreError.profileExpired
            }

            // Stage the archive.
            let archive = try FileBackedZipArchiveReader(contentsOf: request.inputURL)
            let inspector = IPAInspector()
            let appInfo = try inspector.inspect(contentsOf: request.inputURL)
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

            let workspace = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-native-\(UUID().uuidString)", isDirectory: true)
            defer {
                if FileManager.default.fileExists(atPath: workspace.path) {
                    do {
                        try FileManager.default.removeItem(at: workspace)
                    } catch {
                        Self.log.error(
                            "signing",
                            "Could not clean temporary signing workspace \(workspace.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }
            request.report(.unpacking, 0.0)
            try archive.extract(prefix: "Payload/", to: workspace)
            request.report(.preparing, 0.2)
            let appDirectory = workspace.appendingPathComponent(
                String(appInfo.appDirectory.dropFirst("Payload/".count)), isDirectory: true)

            // Modify: metadata edits, then injection — both land before
            // anything is hashed.
            var signedIdentifier = appInfo.bundleIdentifier
            if let edits = request.edits, !edits.isEmpty {
                do {
                    signedIdentifier = try PackageEditor().apply(edits, to: appDirectory)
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
                do {
                    let review = try DylibInjector.review(
                        payloads: request.injections, into: appDirectory,
                        options: request.injectionOptions)
                    let warningDetail: String
                    if review.dependencyWarnings.isEmpty {
                        warningDetail = "Static dependency scan found no non-system libraries; runtime compatibility is not guaranteed."
                    } else {
                        let visibleWarnings = review.dependencyWarnings.prefix(20).joined(separator: " ")
                        let omittedCount = max(0, review.dependencyWarnings.count - 20)
                        warningDetail =
                            "Dependency/runtime compatibility is unverified: \(visibleWarnings)"
                            + (omittedCount == 0 ? "" : " \(omittedCount) additional warning(s) omitted.")
                    }
                    request.report(.injecting, 0.25, detail: warningDetail)
                    try DylibInjector.inject(
                        payloads: request.injections, into: appDirectory,
                        options: request.injectionOptions)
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
            let embeddedProfiles = try BundleSigningSupport.embedProfiles(
                in: appDirectory, mainProfile: request.profile,
                extensionProfiles: request.extensionProfiles,
                identity: request.identity, deviceUDID: request.deviceUDID,
                profileAssignments: request.profileAssignments)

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

            // Repack.
            try Task.checkCancellation()
            request.report(.repacking, 0.9)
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

            Self.log.info(
                "signing",
                "Native signer signed \(appInfo.displayName) with \(signedCount) images")
            return SigningResult(
                outputURL: request.outputURL,
                bundleIdentifier: signedIdentifier,
                signedImageCount: signedCount,
                profileUUID: request.profile.uuid,
                duration: Date().timeIntervalSince(startedAt),
                warnings: warnings
            )
        #else
            throw StoreError.signingFailed("Signing requires the platform security framework.")
        #endif
    }
}
