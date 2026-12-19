import Foundation

/// The staged resign engine.
///
/// Stages, in order: validate → stage → modify → embed → sign → verify.
/// Each stage completes before the next begins, and the run only
/// reports success after `StandardVerifier` re-opens the output and
/// confirms it structurally. This engine does not inject tweak
/// payloads — requests that carry injections resolve to an engine that
/// declares that capability instead.
public struct StandardSigningEngine: SigningEngine {
    private static let log = StoreLog.shared

    public let id = EngineSelection.standard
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
        guard !request.identity.isExpired() else {
            throw StoreError.signingFailed("The signing certificate has expired.")
        }
        guard request.profile.isValid() else {
            throw StoreError.profileExpired
        }
        guard request.injections.isEmpty else {
            throw StoreError.noCompatibleEngine(
                "Standard cannot inject tweak payloads")
        }

        // Stage 2 — stage the archive on disk.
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
            .appendingPathComponent("KagiStore-standard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try archive.extract(prefix: "Payload/", to: workspace)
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
        guard matcher.covering(signedIdentifier) != nil else {
            throw StoreError.profileUnavailable(
                "no profile covers \(signedIdentifier)")
        }

        // Stage 4 — embed the profile exactly as imported.
        let profileURL = appDirectory.appendingPathComponent("embedded.mobileprovision")
        try request.profile.rawData.write(to: profileURL, options: .atomic)

        // Stage 5 — sign every Mach-O image through shared support.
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

        // Stage 6 — verify structurally before reporting success.
        try StructuralVerifier.verify(outputURL: request.outputURL,
                                    expectedIdentifier: signedIdentifier,
                                    expectedImageCount: signedCount)

        Self.log.info("signing",
                      "Standard engine signed \(appInfo.displayName) with \(signedCount) images")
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
