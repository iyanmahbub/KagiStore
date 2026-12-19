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
    /// Extra entitlements to merge when the profile grants them.
    public let entitlementOverrides: [String: Any]
    /// Ask for the increased-memory-limit capability.
    public let increaseMemoryLimit: Bool
    /// Identifier written into each code directory; defaults to each
    /// bundle's own identifier.
    public let identifierOverride: String?
    /// Metadata and file edits applied to the bundle before signing.
    public let edits: PackageEditOptions?
    /// Tweak payloads (dylibs, frameworks, debs) injected before signing.
    public let injections: [URL]
    /// Where injected payloads are placed and linked.
    public let injectionOptions: InjectionOptions
    /// App-group subset to keep when the profile grants several.
    public let appGroups: Set<String>?

    public init(inputURL: URL, outputURL: URL, identity: PKCS12Identity,
                profile: ProvisioningProfile,
                entitlementOverrides: [String: Any] = [:],
                increaseMemoryLimit: Bool = false,
                identifierOverride: String? = nil,
                edits: PackageEditOptions? = nil,
                injections: [URL] = [],
                injectionOptions: InjectionOptions = InjectionOptions(),
                appGroups: Set<String>? = nil) {
        self.inputURL = inputURL
        self.outputURL = outputURL
        self.identity = identity
        self.profile = profile
        self.entitlementOverrides = entitlementOverrides
        self.increaseMemoryLimit = increaseMemoryLimit
        self.identifierOverride = identifierOverride
        self.edits = edits
        self.injections = injections
        self.injectionOptions = injectionOptions
        self.appGroups = appGroups
    }
}

/// What a signing run produced.
public struct SigningOutcome: Sendable {
    public let outputURL: URL
    /// Bundle identifier of the signed app.
    public let bundleIdentifier: String
    /// How many Mach-O images were signed.
    public let signedImageCount: Int
    /// UUID of the embedded provisioning profile.
    public let profileUUID: String
    /// Duration of the run.
    public let duration: TimeInterval
}

/// The signing engine interface.
///
/// The production implementation is `NativeCodeSigner`; tests inject a
/// recorder to observe pipeline behaviour without touching cryptography.
public protocol CodeSigner: Sendable {
    func sign(_ request: SigningRequest) async throws -> SigningOutcome
}
