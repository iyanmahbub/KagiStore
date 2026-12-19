import Foundation

/// The deep-verification signing engine.
///
/// Runs the full resigning pipeline — staging, metadata edits, tweak
/// injection, profile embedding, per-image signatures — and then does
/// what no other engine does: re-opens the finished package and
/// re-parses every signature it produced, re-hashing code-directory
/// pages against the bytes on disk before the run may report success.
public struct NativeSigningEngine: SigningEngine {
    private static let log = StoreLog.shared

    public let id = EngineSelection.native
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
        guard !request.identity.isExpired() else {
            throw StoreError.signingFailed("The signing certificate has expired.")
        }
        guard request.profile.isValid() else {
            throw StoreError.profileExpired
        }

        // Stage the archive.
        let archive = try ZipArchiveReader(contentsOf: request.inputURL)
        let inspector = IPAInspector()
        let appInfo = try inspector.inspect(archive)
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

        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-native-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try archive.extract(prefix: "Payload/", to: workspace)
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
        if !request.injections.isEmpty {
            do {
                try PackageInjector(options: request.injectionOptions)
                    .inject(payloads: request.injections, into: appDirectory)
            } catch {
                throw StoreError.signingFailed("injection failed: \(error.localizedDescription)")
            }
        }
        guard matcher.covering(signedIdentifier) != nil else {
            throw StoreError.profileUnavailable(
                "no profile covers \(signedIdentifier)")
        }

        // Embed the profile exactly as imported.
        let profileURL = appDirectory.appendingPathComponent("embedded.mobileprovision")
        try request.profile.rawData.write(to: profileURL, options: .atomic)

        // Sign every Mach-O image.
        let mainExecutable = appInfo.executableName.map {
            appDirectory.appendingPathComponent($0)
        }
        let mainInfoPlist = appDirectory.appendingPathComponent("Info.plist")
        let images = try BundleSigningSupport.collectMachOImages(in: workspace)
        guard !images.isEmpty else {
            throw StoreError.signingFailed("No Mach-O images found in the package.")
        }
        var signedCount = 0
        for imageURL in images {
            let context = try BundleSigningSupport.context(
                for: imageURL, workspace: workspace, appInfo: appInfo,
                signedIdentifier: signedIdentifier,
                mainExecutable: mainExecutable,
                mainInfoPlist: mainInfoPlist,
                profile: request.profile, request: request)
            try BundleSigningSupport.signImage(at: imageURL, context: context,
                                               request: request)
            signedCount += 1
        }

        // Repack.
        var writer = ZipArchiveWriter()
        try writer.addDirectory(workspace)
        try writer.write(to: request.outputURL)

        // Verify: structural first, then re-parse every signature.
        try StructuralVerifier.verify(outputURL: request.outputURL,
                                      expectedIdentifier: signedIdentifier,
                                      expectedImageCount: signedCount)
        try SignatureVerifier.verify(outputURL: request.outputURL)

        Self.log.info("signing",
                      "Native engine signed \(appInfo.displayName) with \(signedCount) images")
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
