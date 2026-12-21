//
//  BundleSigningSupport.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Bundle walking, resource sealing, and per-image signing shared by
/// the Core, Standard, and Native signers.
///
/// The signing order mirrors the platform signer: images are processed
/// bundle by bundle, deepest bundle first — a bundle's loose images are
/// signed, then its `_CodeSignature/CodeResources` seal is written over
/// the finished bytes, and only then is the bundle's own executable
/// signed (the executable is the one file the seal excludes). Every
/// bundle therefore sees its dependencies in their final, signed state,
/// and the main executable is signed last of all.
enum BundleSigningSupport {
    /// What one Mach-O image needs in its signature.
    struct ImageContext {
        let identifier: String
        /// Entitlements plist, attached only to app and extension
        /// executables.
        let entitlements: Data?
        /// DER-encoded entitlements for the DER-entitlements slot.
        let derEntitlements: Data?
        /// Info.plist whose hash goes into special slot 1.
        let infoPlist: Data?
        /// SHA-256 of the owning bundle's CodeResources seal.
        let resourcesHash: Data?
        /// Adds the get-task-allow executable-segment flag.
        let taskUnrestricted: Bool
        /// Sets the executable-segment main-binary flag (app and
        /// extension executables carry it).
        let isMainBinary: Bool
    }

    /// One code bundle in the package: a directory with an Info.plist
    /// whose name marks it as code (`.app`, `.appex`, `.framework`,
    /// `.xctest`).
    private struct CodeBundle {
        let directory: URL
        let depth: Int
        let executableName: String?
        let identifier: String
        /// `.app` and `.appex` bundles sign with entitlements and the
        /// main-binary flag; frameworks do not.
        let isAppBundle: Bool
    }

    /// Signs every Mach-O image under `workspace` and writes every code
    /// bundle's resource seal, in platform order. Returns how many
    /// images were signed.
    static func signImages(
        workspace: URL,
        appDirectory: URL,
        appInfo: AppBundleInfo,
        signedIdentifier: String,
        profile: ProvisioningProfile,
        request: SigningRequest
    ) throws -> Int {
        stripStaleArtifacts(in: appDirectory)
        let bundles = collectCodeBundles(
            appDirectory: appDirectory,
            appInfo: appInfo,
            signedIdentifier: signedIdentifier)
        let images = try collectMachOImages(in: workspace)
        let ownerOf = ownershipMap(bundles: bundles)

        var signedCount = 0
        var pending = images
        // Fraction for the image about to be signed: the signing band
        // runs 0.3 → 0.9 across every image in the package.
        func signingFraction() -> Double {
            0.3 + 0.6 * Double(signedCount + 1) / Double(max(images.count, 1))
        }
        request.report(.signing, 0.3)
        // Deepest bundle first so nested bundles finish — including
        // their seals — before the parent bundle hashes their bytes.
        for bundle in bundles.sorted(by: {
            $0.depth > $1.depth
                || ($0.depth == $1.depth && $0.directory.path < $1.directory.path)
        }) {
            var loose: [URL] = []
            var executable: URL?
            for image in pending where isOwned(image, by: bundle, ownerOf: ownerOf) {
                if isExecutable(image, of: bundle) {
                    executable = image
                } else {
                    loose.append(image)
                }
            }
            pending.removeAll { isOwned($0, by: bundle, ownerOf: ownerOf) }

            for image in loose.sorted(by: { $0.path < $1.path }) {
                let context = supportContext(for: image)
                request.report(
                    .signing, signingFraction(),
                    detail: image.lastPathComponent)
                try signImage(at: image, context: context, request: request)
                signedCount += 1
            }

            let sealHash = try sealBundle(bundle)
            if let executable {
                let context = try executableContext(
                    for: executable,
                    bundle: bundle,
                    sealHash: sealHash,
                    appDirectory: appDirectory,
                    signedIdentifier: signedIdentifier,
                    profile: profile,
                    request: request)
                request.report(
                    .signing, signingFraction(),
                    detail: executable.lastPathComponent)
                try signImage(at: executable, context: context, request: request)
                signedCount += 1
            }
        }

        // Images outside every code bundle (unusual, but legal in a
        // package) still get signed — without a seal to join.
        for image in pending.sorted(by: { $0.path < $1.path }) {
            request.report(
                .signing, signingFraction(),
                detail: image.lastPathComponent)
            try signImage(
                at: image, context: supportContext(for: image),
                request: request)
            signedCount += 1
        }
        return signedCount
    }

    /// Removes leftovers that must not ship inside the freshly signed
    /// package: stale `_CodeSignature` directories (every code bundle's
    /// seal is rewritten during this run), placeholder/junk signature
    /// markers, and watch app bundles missing an Info.plist that
    /// could never launch.
    private static func stripStaleArtifacts(in appDirectory: URL) {
        let manager = FileManager.default
        var stale: [URL] = []
        if let enumerator = manager.enumerator(
            at: appDirectory,
            includingPropertiesForKeys: [.isDirectoryKey])
        {
            for case let url as URL in enumerator
            where url.lastPathComponent == "_CodeSignature" {
                stale.append(url)
            }
        }
        for name in ["com.apple.WatchPlaceholder", "SignedByEsign"] {
            stale.append(appDirectory.appendingPathComponent(name))
        }
        for url in stale {
            try? manager.removeItem(at: url)
        }

        let watch = appDirectory.appendingPathComponent("Watch")
        if let contents = try? manager.contentsOfDirectory(
            at: watch, includingPropertiesForKeys: nil)
        {
            for app in contents
            where app.pathExtension == "app"
                && !manager.fileExists(
                    atPath: app.appendingPathComponent("Info.plist").path)
            {
                try? manager.removeItem(at: app)
            }
        }
    }

    /// Every Mach-O file under `root`, unordered; `signImages` decides
    /// the signing sequence.
    static func collectMachOImages(in root: URL) throws -> [URL] {
        let manager = FileManager.default
        guard
            let enumerator = manager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey])
        else {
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
        return results
    }

    // MARK: - Bundle discovery

    private static func collectCodeBundles(
        appDirectory: URL,
        appInfo: AppBundleInfo,
        signedIdentifier: String
    ) -> [CodeBundle] {
        let manager = FileManager.default
        var bundles: [CodeBundle] = []

        func makeBundle(directory: URL, depth: Int, identifier: String?) -> CodeBundle? {
            guard
                let data = try? Data(
                    contentsOf:
                        directory.appendingPathComponent("Info.plist")),
                let plist = try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil) as? [String: Any]
            else {
                return nil
            }
            let name = directory.lastPathComponent
            let executable = plist["CFBundleExecutable"] as? String
            let bundleID =
                (plist["CFBundleIdentifier"] as? String)
                ?? identifier ?? directory.lastPathComponent
            return CodeBundle(
                directory: directory, depth: depth,
                executableName: executable,
                identifier: bundleID,
                isAppBundle: name.hasSuffix(".app")
                    || name.hasSuffix(".appex"))
        }

        // The root bundle signs under the identifier the edits left.
        let root =
            makeBundle(
                directory: appDirectory, depth: 0,
                identifier: signedIdentifier)
            ?? CodeBundle(
                directory: appDirectory, depth: 0,
                executableName: appInfo.executableName,
                identifier: signedIdentifier, isAppBundle: true)
        bundles.append(root)

        guard
            let enumerator = manager.enumerator(
                at: appDirectory, includingPropertiesForKeys: [.isDirectoryKey],
                options: [])
        else { return bundles }
        let rootPath = appDirectory.standardizedFileURL.path
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
                values.isDirectory == true
            else { continue }
            guard CodeResourcesBuilder.isCodeBundleDirectory(url.lastPathComponent)
            else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else { continue }
            let depth = path.dropFirst(rootPath.count + 1)
                .split(separator: "/").count
            if let bundle = makeBundle(
                directory: url, depth: depth,
                identifier: nil)
            {
                bundles.append(bundle)
            }
        }
        return bundles
    }

    private static func ownershipMap(bundles: [CodeBundle]) -> [String: CodeBundle] {
        var map: [String: CodeBundle] = [:]
        for bundle in bundles {
            map[bundle.directory.standardizedFileURL.path] = bundle
        }
        return map
    }

    private static func isOwned(
        _ image: URL, by bundle: CodeBundle,
        ownerOf: [String: CodeBundle]
    ) -> Bool {
        owner(for: image, ownerOf: ownerOf)?.directory.path == bundle.directory.path
    }

    /// The nearest code bundle containing `image` (the image's owner).
    private static func owner(
        for image: URL,
        ownerOf: [String: CodeBundle]
    ) -> CodeBundle? {
        var candidate = image.deletingLastPathComponent()
        while true {
            if let bundle = ownerOf[candidate.standardizedFileURL.path] {
                return bundle
            }
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { return nil }
            candidate = parent
        }
    }

    private static func isExecutable(_ image: URL, of bundle: CodeBundle) -> Bool {
        guard let name = bundle.executableName else { return false }
        return image.resolvingSymlinksInPath().path
            == bundle.directory.appendingPathComponent(name)
            .resolvingSymlinksInPath().path
    }

    // MARK: - Resource seal

    /// Rewrites one bundle's `_CodeSignature/CodeResources` over its
    /// finished bytes and returns the seal's SHA-256 (the value the
    /// executable's code directory records in special slot 3).
    private static func sealBundle(_ bundle: CodeBundle) throws -> Data {
        let manager = FileManager.default
        let signatureDirectory = bundle.directory
            .appendingPathComponent("_CodeSignature")
        try? manager.removeItem(at: signatureDirectory)
        let seal = try CodeResourcesBuilder.build(
            bundleDirectory: bundle.directory,
            mainExecutableName: bundle.executableName)
        try manager.createDirectory(
            at: signatureDirectory,
            withIntermediateDirectories: true)
        try seal.write(
            to:
                signatureDirectory
                .appendingPathComponent("CodeResources"), options: .atomic)
        return SHA256.hash(seal)
    }

    // MARK: - Contexts

    private static func supportContext(for url: URL) -> ImageContext {
        ImageContext(
            identifier: bundleIdentifierForSupportBinary(at: url),
            entitlements: nil, derEntitlements: nil,
            infoPlist: nil, resourcesHash: nil,
            taskUnrestricted: false, isMainBinary: false)
    }

    #if canImport(Security)
        private static func executableContext(
            for url: URL,
            bundle: CodeBundle,
            sealHash: Data,
            appDirectory: URL,
            signedIdentifier: String,
            profile: ProvisioningProfile,
            request: SigningRequest
        ) throws -> ImageContext {
            let isRoot =
                bundle.directory.standardizedFileURL.path
                == appDirectory.standardizedFileURL.path
            var identifier = bundle.identifier
            var entitlements: [String: Any]?
            if bundle.isAppBundle {
                let requestedEntitlements = try request.entitlementOverrides.propertyListValues()
                let selectedProfile = try SigningEligibility.profile(
                    for: bundle.identifier,
                    isMainBundle: isRoot,
                    mainProfile: profile,
                    extensionProfiles: request.extensionProfiles)
                if isRoot {
                    // Main executable: the identifier the edits resolved to,
                    // entitlements from its own verified profile.
                    identifier = request.identifierOverride ?? signedIdentifier
                    entitlements = try EntitlementsPolicy.resolve(
                        profile: selectedProfile, bundleIdentifier: signedIdentifier,
                        requested: requestedEntitlements,
                        increaseMemoryLimit: request.increaseMemoryLimit,
                        appGroups: request.appGroups)
                } else {
                    // Each extension gets entitlements from its own exact profile.
                    entitlements = try EntitlementsPolicy.resolve(
                        profile: selectedProfile, bundleIdentifier: bundle.identifier,
                        requested: requestedEntitlements,
                        increaseMemoryLimit: request.increaseMemoryLimit,
                        appGroups: request.appGroups)
                }
            }
            let infoPlist = try? Data(
                contentsOf:
                    bundle.directory.appendingPathComponent("Info.plist"))
            let encoded = try entitlements.map(EntitlementsPolicy.encode)
            let der = try entitlements.map(EntitlementsPolicy.encodeDER)
            return ImageContext(
                identifier: identifier,
                entitlements: encoded,
                derEntitlements: der,
                infoPlist: infoPlist,
                resourcesHash: sealHash,
                taskUnrestricted: bool(entitlements?["get-task-allow"]),
                isMainBinary: bundle.isAppBundle)
        }
    #else
        private static func executableContext(
            for url: URL,
            bundle: CodeBundle,
            sealHash: Data,
            appDirectory: URL,
            signedIdentifier: String,
            profile: ProvisioningProfile,
            request: SigningRequest
        ) throws -> ImageContext {
            throw StoreError.signingFailed(
                "Signing requires the platform security framework.")
        }
    #endif

    private static func bool(_ value: Any?) -> Bool {
        (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? false
    }

    private static func bundleIdentifierForSupportBinary(at url: URL) -> String {
        // Prefer the owning bundle's CFBundleIdentifier (frameworks carry
        // their own Info.plist next to the binary).
        let parent = url.deletingLastPathComponent()
        let infoPlist = parent.appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: infoPlist),
            let plist = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil) as? [String: Any],
            let identifier = plist["CFBundleIdentifier"] as? String
        {
            return identifier
        }
        return url.lastPathComponent
    }

    #if canImport(Security)
        /// Writes the code directory, requirements, entitlements (plist and
        /// DER), resource hash, and CMS signature into one image, resolving
        /// the size fixed point by re-signing until the recorded and actual
        /// CMS sizes agree.
        static func signImage(
            at url: URL, context: ImageContext,
            request: SigningRequest
        ) throws {
            let originalData = try Data(contentsOf: url)
            if MachOFatImage.looksLikeFat(originalData) {
                // Fat images: sign each slice on its own — slice
                // offsets are slice-relative — then rebuild the container
                // with the recorded alignments.
                var patches: [MachOFatImage.SlicePatch] = []
                for slice in try MachOFatImage.parse(originalData) {
                    guard
                        let signed = try signThin(
                            slice.data, named: url.lastPathComponent,
                            context: context, request: request)
                    else {
                        throw StoreError.signingFailed(
                            "universal slice is not a signable Mach-O: "
                                + url.lastPathComponent)
                    }
                    patches.append(
                        MachOFatImage.SlicePatch(
                            cputype: slice.cputype, cpusubtype: slice.cpusubtype,
                            align: slice.align, data: signed))
                }
                guard !patches.isEmpty else { return }
                try MachOFatImage.reassemble(patches).write(to: url, options: .atomic)
                return
            }
            guard
                let signed = try signThin(
                    originalData,
                    named: url.lastPathComponent,
                    context: context, request: request)
            else {
                // Not a parseable image — resource blobs and scripts can
                // look binary without being Mach-O.
                return
            }
            try signed.write(to: url, options: .atomic)
        }

        /// Signs one thin image and returns its bytes. Returns nil when the
        /// file is not a signable Mach-O; throws when it is one that must
        /// not be signed (FairPlay-encrypted, unconverged signature).
        private static func signThin(
            _ originalData: Data, named name: String,
            context: ImageContext,
            request: SigningRequest
        ) throws -> Data? {
            let image: MachOImage
            do {
                image = try MachOImage(data: originalData)
            } catch let error as MachOImage.MachOError {
                if error == .universalUnsupported {
                    throw StoreError.signingFailed(
                        "universal binaries cannot be signed: " + name)
                }
                return nil
            } catch {
                return nil
            }
            guard !image.isEncrypted else {
                throw StoreError.signingFailed(
                    "the binary is FairPlay-encrypted and cannot be signed: "
                        + name)
            }

            let contentEnd = try image.signatureContentEnd()
            let codeSlots = CodeSignatureBuilder.codeSlotCount(for: contentEnd)
            let requirements = CodeSignatureBuilder.requirementsBlob(
                identifier: context.identifier)
            var entitlementsBlob: Data?
            if let entitlements = context.entitlements {
                entitlementsBlob = CodeSignatureBuilder.entitlementsBlob(entitlements)
            }
            var derBlob: Data?
            if let der = context.derEntitlements {
                derBlob = CodeSignatureBuilder.derEntitlementsBlob(der)
            }

            var specialHashes: [Int: Data] = [
                CodeSignatureBuilder.specialSlotRequirements: SHA256.hash(requirements)
            ]
            if let infoPlist = context.infoPlist {
                specialHashes[CodeSignatureBuilder.specialSlotInfoPlist] = SHA256.hash(infoPlist)
            }
            if let resourcesHash = context.resourcesHash,
                resourcesHash.count == CodeSignatureBuilder.hashSize
            {
                specialHashes[CodeSignatureBuilder.specialSlotResources] = resourcesHash
            }
            if let entitlementsBlob {
                specialHashes[CodeSignatureBuilder.specialSlotEntitlements] = SHA256.hash(entitlementsBlob)
            }
            if let derBlob {
                specialHashes[CodeSignatureBuilder.specialSlotDEREntitlements] = SHA256.hash(derBlob)
            }
            let specialSlots = specialHashes.keys.max() ?? 2
            let team = request.identity.teamIdentifier
            let cdSize = CodeSignatureBuilder.codeDirectorySize(
                identifier: context.identifier, teamIdentifier: team,
                specialSlots: specialSlots, codeSlots: codeSlots)

            var previousCMSCount: Int? = nil
            var signedBlob: Data?

            for _ in 0..<8 {
                let cmsEstimate = previousCMSCount ?? 1024
                let blobSize = CodeSignatureBuilder.embeddedSize(
                    codeDirectory: cdSize, requirements: requirements.count,
                    entitlements: entitlementsBlob?.count,
                    derEntitlements: derBlob?.count, cms: cmsEstimate)

                var attempt = try MachOImage(data: originalData)
                let contentRange = try attempt.prepareSignatureSlot(
                    contentEnd: contentEnd, blobSize: blobSize)
                let content = Array(attempt.signedContent[contentRange])

                let pages = CodeSignatureBuilder.pageHashes(
                    content: content, codeLimit: contentEnd)
                let codeDirectory = CodeSignatureBuilder.codeDirectory(
                    .init(
                        identifier: context.identifier,
                        teamIdentifier: team,
                        flags: 0,
                        codeLimit: contentEnd,
                        pageHashes: pages,
                        specialHashes: specialHashes,
                        execSegmentRange: attempt.textSegmentRange,
                        isMainBinary: context.isMainBinary,
                        taskUnrestricted: context.taskUnrestricted))

                let cms = try CMSSigner.sign(
                    content: codeDirectory,
                    identity: request.identity)
                let actualSize = CodeSignatureBuilder.embeddedSize(
                    codeDirectory: codeDirectory.count, requirements: requirements.count,
                    entitlements: entitlementsBlob?.count,
                    derEntitlements: derBlob?.count, cms: cms.count)

                if actualSize == blobSize {
                    let superblob = CodeSignatureBuilder.embed(
                        codeDirectory: codeDirectory, requirements: requirements,
                        entitlements: entitlementsBlob,
                        derEntitlements: derBlob, cms: cms)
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
            return signedBlob
        }
    #endif
}
