//
//  SigningRequest.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Everything a signing run needs.
public struct SigningRequest: Sendable {
    /// The package to sign, on disk.
    public let inputURL: URL
    /// Where the signed package is written.
    public let outputURL: URL
    /// The developer identity to sign with.
    public let identity: PKCS12Identity
    /// The provisioning profile to embed.
    public let profile: ProvisioningProfile
    /// Fresh, verified OCSP result required before a signer accepts the identity.
    public let revocationStatus: RevocationStatus?
    /// UDID selected for the install target, when known.
    public let deviceUDID: String?
    /// Extra entitlements to merge when the profile grants them.
    public let entitlementOverrides: EntitlementOverrides
    /// Ask for the increased-memory-limit capability.
    public let increaseMemoryLimit: Bool
    /// Optional main-app CodeDirectory identifier. It must exactly match
    /// the final signed bundle identifier; a divergent override is rejected
    /// because it would make the signature disagree with bundle metadata.
    public let identifierOverride: String?
    /// Metadata and file edits applied to the bundle before signing.
    public let edits: PackageEditOptions?
    /// Tweak payloads (dylibs, frameworks, debs) injected before signing.
    public let injections: [URL]
    /// Where injected payloads are placed and linked.
    public let injectionOptions: InjectionOptions
    /// App-group subset to keep when the profile grants several.
    public let appGroups: Set<String>?
    /// Additional profiles that may authorize nested `.appex` and companion
    /// `.app` targets such as Watch apps and App Clips. Every nested target
    /// requires its own selected profile from this list; the main app's
    /// profile never authorizes a nested app by association.
    public let extensionProfiles: [ProvisioningProfile]
    /// User-reviewed profile UUID by target bundle ID. Every assignment is
    /// revalidated against the current identity/profile set by strict signing.
    public let profileAssignments: [String: String]
    /// Optional sink for structured progress events. The signing
    /// engines report every stage transition here; pass `nil` for
    /// silent operation.
    public let progressHandler: (@Sendable (SigningProgress) -> Void)?

    public init(
        inputURL: URL, outputURL: URL, identity: PKCS12Identity,
        profile: ProvisioningProfile,
        revocationStatus: RevocationStatus? = nil,
        deviceUDID: String? = nil,
        entitlementOverrides: [String: Any] = [:],
        increaseMemoryLimit: Bool = false,
        identifierOverride: String? = nil,
        edits: PackageEditOptions? = nil,
        injections: [URL] = [],
        injectionOptions: InjectionOptions = InjectionOptions(),
        appGroups: Set<String>? = nil,
        extensionProfiles: [ProvisioningProfile] = [],
        profileAssignments: [String: String] = [:],
        progressHandler: (@Sendable (SigningProgress) -> Void)? = nil
    ) {
        self.inputURL = inputURL
        self.outputURL = outputURL
        self.identity = identity
        self.profile = profile
        self.revocationStatus = revocationStatus
        self.deviceUDID = deviceUDID
        self.entitlementOverrides = EntitlementOverrides(entitlementOverrides)
        self.increaseMemoryLimit = increaseMemoryLimit
        self.identifierOverride = identifierOverride
        self.edits = edits
        self.injections = injections
        self.injectionOptions = injectionOptions
        self.appGroups = appGroups
        self.extensionProfiles = extensionProfiles
        self.profileAssignments = profileAssignments
        self.progressHandler = progressHandler
    }

    /// Emits one progress event when a handler is attached.
    func report(
        _ stage: SigningProgressStage, _ fraction: Double,
        detail: String? = nil
    ) {
        progressHandler?(
            SigningProgress(
                stage: stage, fraction: fraction,
                detail: detail))
    }
}
