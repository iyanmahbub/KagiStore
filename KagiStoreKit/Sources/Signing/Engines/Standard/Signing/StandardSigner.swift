//
//  StandardSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The staged resign signer.
///
/// Stages, in order: validate → stage → modify → embed → sign → verify.
/// Each stage completes before the next begins, and the run only
/// reports success after `StructuralVerifier` re-opens the output and
/// confirms it structurally. This signer does not inject tweak
/// payloads — requests that carry injections resolve to a signer that
/// declares that capability instead.
public struct StandardSigner: CodeSigner {
    private static let log = StoreLog.shared

    public let id = SigningBackendSelection.standard
    public let displayName = "Standard"
    public let capabilities: SigningCapabilities = [
        .bundleStaging, .metadataEdits, .entitlementsRewrite,
        .profileEmbedding, .multiImageSigning, .structuralVerification,
    ]

    public init() {}

    public func sign(_ request: SigningRequest) async throws -> SigningResult {
        #if canImport(Security)
            let startedAt = Date()

            // Stage 1 — validate.
            guard request.identity.isValid() else {
                throw StoreError.signingFailed("The signing certificate is outside its validity period or has incomplete validity dates.")
            }
            guard request.profile.isValid() else {
                throw StoreError.profileExpired
            }
            guard request.injections.isEmpty else {
                throw StoreError.noCompatibleSigner(
                    "Standard cannot inject tweak payloads")
            }

            // Stage 2 — stage the archive on disk.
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
                deviceUDID: request.deviceUDID)

            let workspace = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-standard-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: workspace) }
            request.report(.unpacking, 0.0)
            try archive.extract(prefix: "Payload/", to: workspace)
            request.report(.preparing, 0.2)
            let appDirectory = workspace.appendingPathComponent(
                String(appInfo.appDirectory.dropFirst("Payload/".count)), isDirectory: true)

            // Stage 3 — modify metadata before anything is hashed.
            var signedIdentifier = appInfo.bundleIdentifier
            if let edits = request.edits, !edits.isEmpty {
                do {
                    signedIdentifier = try PackageEditor().apply(edits, to: appDirectory)
                } catch {
                    throw StoreError.signingFailed("package edits failed: \(error.localizedDescription)")
                }
            }
            guard request.profile.isValid(),
                request.profile.covers(bundleIdentifier: signedIdentifier),
                request.profile.teamIdentifierFromEntitlements == request.identity.teamIdentifier
            else {
                throw StoreError.profileUnavailable(
                    "the verified profile, identity team, and edited bundle identifier do not match")
            }

            // Stage 4 — embed the profile exactly as imported.
            let profileURL = appDirectory.appendingPathComponent("embedded.mobileprovision")
            try request.profile.rawData.write(to: profileURL, options: .atomic)

            // Stage 5 — sign every Mach-O image through shared support.
            let images = try BundleSigningSupport.collectMachOImages(in: workspace)
            guard !images.isEmpty else {
                throw StoreError.signingFailed("No Mach-O images found in the package.")
            }

            let signedCount = try BundleSigningSupport.signImages(
                workspace: workspace, appDirectory: appDirectory, appInfo: appInfo,
                signedIdentifier: signedIdentifier, profile: request.profile,
                request: request)

            // Repack.
            request.report(.repacking, 0.9)
            var writer = ZipArchiveWriter()
            try writer.addDirectory(workspace)
            try writer.write(to: request.outputURL)

            // Stage 6 — verify structurally before reporting success.
            try StructuralVerifier.verify(
                outputURL: request.outputURL,
                expectedIdentifier: signedIdentifier,
                expectedImageCount: signedCount)

            Self.log.info(
                "signing",
                "Standard signer signed \(appInfo.displayName) with \(signedCount) images")
            return SigningResult(
                outputURL: request.outputURL,
                bundleIdentifier: signedIdentifier,
                signedImageCount: signedCount,
                profileUUID: request.profile.uuid,
                duration: Date().timeIntervalSince(startedAt),
                warnings: try SigningWarnings.collect(for: request)
            )
        #else
            throw StoreError.signingFailed("Signing requires the platform security framework.")
        #endif
    }
}
