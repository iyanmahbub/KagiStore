import Foundation

/// The production signing signer.
///
/// `CoreSigner` runs the full resigning pipeline over a package:
///
/// 1. unpack the archive and read the app's metadata,
/// 2. verify the provisioning profile covers the app and its extensions,
/// 3. embed the profile in the bundle,
/// 4. sign every Mach-O image — app executable, extensions, frameworks —
///    with a code directory, designated requirement, entitlements, and a CMS
///    signature from the imported identity,
/// 5. repack the archive and verify the result by re-inspecting it.
///
/// The CMS size is not known until the code directory exists, and the code
/// directory hashes the very fields that record the CMS size; the signer
/// resolves that fixed point by re-signing until the recorded and actual
/// sizes agree (converges in a couple of passes for both RSA and ECDSA
/// keys).
public struct CoreSigner: CodeSigner {
    private static let log = StoreLog.shared

    public let id = SigningBackendSelection.core
    public let displayName = "Core"
    /// The original pipeline: everything except deep re-parsing of the
    /// signatures it produced (that is the Native signer's job).
    public let capabilities: SigningCapabilities = [
        .bundleStaging, .metadataEdits, .tweakInjection, .entitlementsRewrite,
        .profileEmbedding, .multiImageSigning, .structuralVerification,
    ]

    public init() {}

    public func sign(_ request: SigningRequest) async throws -> SigningResult {
        #if canImport(Security)
        let startedAt = Date()

        guard !request.identity.isExpired() else {
            throw StoreError.signingFailed("The signing certificate has expired.")
        }

        let archive = try ZipArchiveReader(contentsOf: request.inputURL)
        let inspector = IPAInspector()
        let appInfo = try inspector.inspect(archive)

        guard request.profile.isValid() else {
            throw StoreError.profileExpired
        }
        // Every bundle — main app and each extension — must find its
        // own covering profile; the main profile never authorizes an
        // extension by association.
        let matcher = ProfileMatcher(profiles: [request.profile] + request.extensionProfiles)
        guard matcher.covering(appInfo.bundleIdentifier) != nil else {
            throw StoreError.profileUnavailable(
                "no profile covers \(appInfo.bundleIdentifier)")
        }
        for ext in appInfo.extensions where matcher.covering(ext.bundleIdentifier) == nil {
            throw StoreError.profileUnavailable(
                "no profile covers extension \(ext.bundleIdentifier)")
        }

        // Unpack to a scratch directory for filesystem-level surgery.
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-signing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        request.report(.unpacking, 0.0)
        try archive.extract(prefix: "Payload/", to: workspace)
        request.report(.preparing, 0.2)

        let appDirectory = workspace.appendingPathComponent(
            String(appInfo.appDirectory.dropFirst("Payload/".count)), isDirectory: true)

        // Pre-sign surgery: metadata edits and tweak injection both land
        // here, before anything is hashed or embedded.
        var signedIdentifier = appInfo.bundleIdentifier
        if let edits = request.edits, !edits.isEmpty {
            do {
                signedIdentifier = try PackageEditor().apply(edits, to: appDirectory)
            } catch {
                throw StoreError.signingFailed("package edits failed: \(error.localizedDescription)")
            }
        }
        if !request.injections.isEmpty {
            request.report(.injecting, 0.25)
            do {
                try PackageInjector(options: request.injectionOptions)
                    .inject(payloads: request.injections, into: appDirectory)
            } catch {
                throw StoreError.signingFailed("injection failed: \(error.localizedDescription)")
            }
        }

        // The identifier the package ends up with must be covered — an edit
        // can rename the bundle away from the original check above.
        guard matcher.covering(signedIdentifier) != nil else {
            throw StoreError.profileUnavailable(
                "no profile covers \(signedIdentifier)")
        }

        // Embed the provisioning profile exactly as it was imported.
        let profileURL = appDirectory.appendingPathComponent("embedded.mobileprovision")
        try request.profile.rawData.write(to: profileURL, options: .atomic)

        // Sign every Mach-O image bundle-by-bundle, writing each code
        // bundle's resource seal before its executable — the platform
        // order: nested bundles first, executables last.
        let signedCount: Int
        #if canImport(Security)
        let images = try BundleSigningSupport.collectMachOImages(in: workspace)
        guard !images.isEmpty else {
            throw StoreError.signingFailed("No Mach-O images found in the package.")
        }
        signedCount = try BundleSigningSupport.signImages(
            workspace: workspace, appDirectory: appDirectory, appInfo: appInfo,
            signedIdentifier: signedIdentifier, profile: request.profile,
            request: request)
        #else
        signedCount = 0
        #endif

        // Repack: every file under the workspace, paths preserved.
        request.report(.repacking, 0.9)
        var writer = ZipArchiveWriter()
        try writer.addDirectory(workspace)
        try writer.write(to: request.outputURL)

        // Prove the package is still readable before reporting success.
        let verified = try inspector.inspect(contentsOf: request.outputURL)
        guard verified.bundleIdentifier == signedIdentifier else {
            throw StoreError.signingFailed("Post-sign verification mismatch")
        }

        Self.log.info("signing",
                      "Signed \(appInfo.displayName) with \(signedCount) images")

        return SigningResult(
            outputURL: request.outputURL,
            bundleIdentifier: signedIdentifier,
            signedImageCount: signedCount,
            profileUUID: request.profile.uuid,
            duration: Date().timeIntervalSince(startedAt)
        )
        #else
        throw StoreError.signingFailed("Signing requires the platform security framework.")
        #endif
    }

}
