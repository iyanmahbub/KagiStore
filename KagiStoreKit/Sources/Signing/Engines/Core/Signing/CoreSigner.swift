//
//  CoreSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The hybrid signer: it runs the deep Native pipeline first and, when
/// that fails, falls back to the staged Standard flow — but only for
/// requests Standard can serve. Standard declares no `tweakInjection`
/// capability, so an injection failure is rethrown instead of being
/// masked by a fallback that would reject the request anyway.
///
/// The CMS fixed point, profile coverage checks, repack, and both
/// verifiers live in the two concrete signers this type combines;
/// nothing here re-implements their pipeline.
public struct CoreSigner: CodeSigner {
    private static let log = StoreLog.shared

    public let id = SigningBackendSelection.core
    public let displayName = "Core"
    /// The union of the flows it combines: Native's set already
    /// covers everything Standard declares.
    public let capabilities: SigningCapabilities = NativeSigner().capabilities

    public init() {}

    public func sign(_ request: SigningRequest) async throws -> SigningResult {
        #if canImport(Security)
            let startedAt = Date()
            do {
                return try await NativeSigner().sign(request)
            } catch let fallback as EligibleSignerFallbackError {
                // A signer may opt into fallback only before authorization,
                // signing, or verification begins. Preserve its reason in the
                // successful result's diagnostics.
                guard request.injections.isEmpty else { throw fallback }
                Self.log.info(
                    "signing",
                    "Core used Standard after an eligible Native startup failure: \(fallback.localizedDescription)")
                let result = try await StandardSigner().sign(request)
                return SigningResult(
                    outputURL: result.outputURL,
                    bundleIdentifier: result.bundleIdentifier,
                    signedImageCount: result.signedImageCount,
                    profileUUID: result.profileUUID,
                    duration: Date().timeIntervalSince(startedAt),
                    warnings: [
                        "Native was unavailable before signing; Standard completed the request: "
                            + fallback.localizedDescription
                    ] + result.warnings)
            }
        #else
            throw StoreError.signingFailed(
                "Signing requires the platform security framework.")
        #endif
    }
}
