import Foundation

/// The production signing engine.
///
/// `CoreSigningEngine` runs the full resigning pipeline over a package:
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
/// directory hashes the very fields that record the CMS size; the engine
/// resolves that fixed point by re-signing until the recorded and actual
/// sizes agree (converges in a couple of passes for both RSA and ECDSA
/// keys).
public struct CoreSigningEngine: SigningEngine {
    private static let log = StoreLog.shared

    public let id = EngineSelection.core
    public let displayName = "Core"
    /// The original pipeline: everything except deep re-parsing of the
    /// signatures it produced (that is the Native engine's job).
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
        try archive.extract(prefix: "Payload/", to: workspace)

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

        let mainExecutable = appInfo.executableName.map {
            appDirectory.appendingPathComponent($0)
        }
        let mainInfoPlist = appDirectory.appendingPathComponent("Info.plist")

        let images = try collectMachOImages(in: workspace)
        guard !images.isEmpty else {
            throw StoreError.signingFailed("No Mach-O images found in the package.")
        }

        var signedCount = 0
        for imageURL in images {
            let context = try signingContext(
                for: imageURL, workspace: workspace, appInfo: appInfo,
                signedIdentifier: signedIdentifier,
                mainExecutable: mainExecutable, mainInfoPlist: mainInfoPlist,
                profile: request.profile, request: request)
            try signImage(at: imageURL, context: context, request: request)
            signedCount += 1
        }

        // Repack: every file under the workspace, paths preserved.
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

    // MARK: - Per-image signing

    /// What one Mach-O image needs in its signature.
    private struct ImageContext {
        let identifier: String
        /// Entitlements plist, attached only to app and extension executables.
        let entitlements: Data?
        /// Info.plist whose hash goes into special slot 1.
        let infoPlist: Data?
        let isMainBinary: Bool
    }

    #if canImport(Security)
    private func signImage(at url: URL, context: ImageContext,
                           request: SigningRequest) throws {
        let originalData = try Data(contentsOf: url)
        guard let image = try? MachOImage(data: originalData) else {
            // Not a parseable 64-bit image — leave it untouched (resource
            // blobs and scripts can look binary without being Mach-O).
            return
        }

        let contentEnd = try image.signatureContentEnd()
        let codeSlots = CodeSignatureBuilder.codeSlotCount(for: contentEnd)
        let requirements = CodeSignatureBuilder.requirementsBlob(
            identifier: context.identifier)
        var entitlementsBlob: Data?
        if let entitlements = context.entitlements {
            entitlementsBlob = CodeSignatureBuilder.entitlementsBlob(entitlements)
        }

        var specialHashes: [Int: Data] = [
            CodeSignatureBuilder.specialSlotRequirements: SHA256.hash(requirements),
        ]
        if let infoPlist = context.infoPlist {
            specialHashes[CodeSignatureBuilder.specialSlotInfoPlist] = SHA256.hash(infoPlist)
        }
        if let entitlementsBlob {
            specialHashes[CodeSignatureBuilder.specialSlotEntitlements] = SHA256.hash(entitlementsBlob)
        }
        let specialSlots = entitlementsBlob == nil ? 2 : 5
        let team = request.identity.teamIdentifier
        let cdSize = CodeSignatureBuilder.codeDirectorySize(
            identifier: context.identifier, teamIdentifier: team,
            specialSlots: specialSlots, codeSlots: codeSlots)

        // Fixed point: the LC fields record the superblob size, the
        // superblob contains the CMS, the CMS covers the code directory,
        // and the code directory hashes the LC fields. Re-sign until the
        // recorded and actual sizes agree.
        var previousCMSCount: Int? = nil
        var signedBlob: Data?

        for _ in 0..<8 {
            let cmsEstimate = previousCMSCount ?? 1024
            let blobSize = CodeSignatureBuilder.embeddedSize(
                codeDirectory: cdSize, requirements: requirements.count,
                entitlements: entitlementsBlob?.count, cms: cmsEstimate)

            var attempt = try MachOImage(data: originalData)
            let contentRange = try attempt.prepareSignatureSlot(
                contentEnd: contentEnd, blobSize: blobSize)
            let content = Array(attempt.signedContent[contentRange])

            let pages = CodeSignatureBuilder.pageHashes(
                content: content, codeLimit: contentEnd)
            let codeDirectory = CodeSignatureBuilder.codeDirectory(
                .init(identifier: context.identifier,
                      teamIdentifier: team,
                      flags: 0,
                      codeLimit: contentEnd,
                      pageHashes: pages,
                      specialHashes: specialHashes,
                      execSegmentRange: attempt.textSegmentRange,
                      isMainBinary: context.isMainBinary))

            let cms = try CMSSigner.sign(content: codeDirectory,
                                         identity: request.identity)
            let actualSize = CodeSignatureBuilder.embeddedSize(
                codeDirectory: codeDirectory.count, requirements: requirements.count,
                entitlements: entitlementsBlob?.count, cms: cms.count)

            if actualSize == blobSize {
                let superblob = CodeSignatureBuilder.embed(
                    codeDirectory: codeDirectory, requirements: requirements,
                    entitlements: entitlementsBlob, cms: cms)
                attempt.attachSignature(superblob, at: contentEnd)
                signedBlob = attempt.data
                break
            }
            previousCMSCount = cms.count
        }

        guard let signedBlob else {
            throw StoreError.signingFailed(
                "signature size did not converge for \(context.identifier)")
        }
        try signedBlob.write(to: url, options: .atomic)
    }
    #endif

    // MARK: - Bundle walking

    private func collectMachOImages(in root: URL) throws -> [URL] {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(at: root,
                                                  includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        var results: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true { continue }
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            let head = (try? handle.read(upToCount: 4)) ?? Data()
            if MachOImage.looksLikeMachO(head) {
                results.append(url)
            }
        }
        return results.sorted { $0.path < $1.path }
    }

    private func signingContext(for url: URL, workspace: URL,
                                appInfo: AppBundleInfo,
                                signedIdentifier: String,
                                mainExecutable: URL?,
                                mainInfoPlist: URL,
                                profile: ProvisioningProfile,
                                request: SigningRequest) throws -> ImageContext {
        let path = url.path

        if let mainExecutable,
           url.resolvingSymlinksInPath().path == mainExecutable.resolvingSymlinksInPath().path {
            let entitlements = try EntitlementsPolicy.resolve(
                profile: profile, bundleIdentifier: signedIdentifier,
                requested: request.entitlementOverrides,
                increaseMemoryLimit: request.increaseMemoryLimit,
                appGroups: request.appGroups)
            let plist = try? Data(contentsOf: mainInfoPlist)
            return ImageContext(identifier: request.identifierOverride ?? signedIdentifier,
                                entitlements: try EntitlementsPolicy.encode(entitlements),
                                infoPlist: plist,
                                isMainBinary: true)
        }

        // Extension executables: everything under PlugIns/<X>.appex that is
        // the bundle's own executable.
        if let appexRange = path.range(of: ".appex/") {
            let appexDirectory = String(path[..<appexRange.upperBound])
            let infoPlistURL = URL(fileURLWithPath: appexDirectory)
                .appendingPathComponent("Info.plist")
            if let data = try? Data(contentsOf: infoPlistURL),
               let plist = try? PropertyListSerialization.propertyList(from: data,
                                                                      options: [],
                                                                      format: nil) as? [String: Any],
               let identifier = plist["CFBundleIdentifier"] as? String {
                let executableName = plist["CFBundleExecutable"] as? String
                let isExecutable = executableName.map {
                    url.lastPathComponent == $0
                } ?? false
                if isExecutable {
                    let entitlements = try EntitlementsPolicy.resolve(
                        profile: profile, bundleIdentifier: identifier,
                        requested: request.entitlementOverrides,
                        increaseMemoryLimit: request.increaseMemoryLimit,
                        appGroups: request.appGroups)
                    return ImageContext(identifier: identifier,
                                        entitlements: try EntitlementsPolicy.encode(entitlements),
                                        infoPlist: data,
                                        isMainBinary: false)
                }
            }
        }

        // Frameworks, libraries, and helpers: identify without entitlements.
        let identifier = bundleIdentifierForSupportBinary(at: url)
        return ImageContext(identifier: identifier, entitlements: nil,
                            infoPlist: nil, isMainBinary: false)
    }

    private func bundleIdentifierForSupportBinary(at url: URL) -> String {
        // Prefer the owning bundle's CFBundleIdentifier (frameworks carry
        // their own Info.plist next to the binary).
        let parent = url.deletingLastPathComponent()
        let infoPlist = parent.appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: infoPlist),
           let plist = try? PropertyListSerialization.propertyList(from: data,
                                                                  options: [],
                                                                  format: nil) as? [String: Any],
           let identifier = plist["CFBundleIdentifier"] as? String {
            return identifier
        }
        return url.lastPathComponent
    }
}
