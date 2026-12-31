//
//  SigningCapabilities.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What a signing signer is able to do.
///
/// Selection compares the capabilities a request requires against the
/// capabilities a signer declares and fails closed when nothing matches:
/// a signer never attempts work outside its declared set.
public struct SigningCapabilities: OptionSet, Sendable, Codable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Unpacks and repacks the package archive.
    public static let bundleStaging = SigningCapabilities(rawValue: 1 << 0)
    /// Applies metadata edits (bundle identifier, display name, version).
    public static let metadataEdits = SigningCapabilities(rawValue: 1 << 1)
    /// Injects tweak payloads before signing.
    public static let tweakInjection = SigningCapabilities(rawValue: 1 << 2)
    /// Rewrites entitlements against the provisioning profile.
    public static let entitlementsRewrite = SigningCapabilities(rawValue: 1 << 3)
    /// Embeds the provisioning profile in the bundle.
    public static let profileEmbedding = SigningCapabilities(rawValue: 1 << 4)
    /// Signs every Mach-O image in the package, not just the main binary.
    public static let multiImageSigning = SigningCapabilities(rawValue: 1 << 5)
    /// Re-opens the output and checks it structurally before reporting
    /// success (readable archive, profile present, signatures in place).
    public static let structuralVerification = SigningCapabilities(rawValue: 1 << 6)
    /// Re-parses each produced signature: superblob and CodeDirectory
    /// validation, page/special-slot hashes, CMS signature and signer binding.
    public static let deepVerification = SigningCapabilities(rawValue: 1 << 7)
    /// Builds an immutable package-specific execution plan before mutation.
    public static let deterministicPlanning = SigningCapabilities(rawValue: 1 << 8)
    /// Validates input/output file boundaries and injection payload types before execution.
    public static let artifactBoundaryValidation = SigningCapabilities(rawValue: 1 << 9)

    /// The baseline every signer must provide to sign at all.
    public static let baseline: SigningCapabilities = [
        .bundleStaging, .entitlementsRewrite, .profileEmbedding,
        .multiImageSigning, .structuralVerification, .deepVerification,
    ]
}
