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
        /// Entitlements plist, attached only to independently provisioned
        /// app and extension executables.
        let entitlements: Data?
        /// DER-encoded entitlements for the DER-entitlements slot.
        let derEntitlements: Data?
        /// Info.plist whose hash goes into special slot 1.
        let infoPlist: Data?
        /// SHA-256 of the owning bundle's CodeResources seal.
        let resourcesHash: Data?
        /// Adds the get-task-allow executable-segment flag.
        let taskUnrestricted: Bool
        /// Sets the executable-segment main-binary flag for app-bundle
        /// executables, including Watch apps and App Clips.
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
        let requiresExecutable: Bool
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
        try stripStaleArtifacts(in: appDirectory)
        let bundles = try collectCodeBundles(
            appDirectory: appDirectory,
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
            try Task.checkCancellation()
            var loose: [URL] = []
            var executable: URL?
            for image in pending where isOwned(image, by: bundle, ownerOf: ownerOf) {
                if isExecutable(image, of: bundle) {
                    executable = image
                } else {
                    loose.append(image)
                }
            }
            if bundle.requiresExecutable, executable == nil {
                throw StoreError.signingFailed(
                    "Required bundle executable is not a readable Mach-O: \(bundle.directory.lastPathComponent)")
            }
            pending.removeAll { isOwned($0, by: bundle, ownerOf: ownerOf) }

            for image in loose.sorted(by: { $0.path < $1.path }) {
                try Task.checkCancellation()
                let context = supportContext(for: image)
                request.report(
                    .signing, signingFraction(),
                    detail: image.lastPathComponent)
                try signImage(at: image, context: context, request: request)
                signedCount += 1
            }

            let sealHash = try sealBundle(bundle) {
                try Task.checkCancellation()
            }
            if let executable {
                try Task.checkCancellation()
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
            try Task.checkCancellation()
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
    /// seal is rewritten during this run) and known placeholder/junk
    /// signature markers. No app, extension, or companion bundle is deleted.
    private static func stripStaleArtifacts(in appDirectory: URL) throws {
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
        for url in stale where manager.fileExists(atPath: url.path) {
            do {
                try manager.removeItem(at: url)
            } catch {
                throw StoreError.signingFailed(
                    "Could not remove stale signing artifact at \(url.path): \(error.localizedDescription)")
            }
        }

        // Never silently drop a companion or extension to make signing pass.
        // Invalid nested bundles are retained and rejected by bundle discovery.
    }

    /// Every Mach-O file under `root`, unordered; `signImages` decides
    /// the signing sequence.
    static func collectMachOImages(in root: URL) throws -> [URL] {
        let manager = FileManager.default
        guard
            let enumerator = manager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        else {
            throw StoreError.signingFailed("Could not enumerate staged package files.")
        }
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        var results: [URL] = []
        var seenPaths = Set<String>()
        for case let url as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(
                    forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            } catch {
                throw StoreError.signingFailed(
                    "Could not inspect staged package member \(url.lastPathComponent): \(error.localizedDescription)")
            }
            if values.isDirectory == true { continue }
            let imageURL: URL
            if values.isSymbolicLink == true {
                imageURL = url.resolvingSymlinksInPath().standardizedFileURL
                let resolvedPath = imageURL.path
                guard resolvedPath.hasPrefix(rootPath + "/") else {
                    throw StoreError.signingFailed(
                        "Package symbolic link escapes the signing workspace: \(url.lastPathComponent)")
                }
                let targetValues = try imageURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard targetValues.isRegularFile == true, targetValues.isSymbolicLink != true else {
                    throw StoreError.signingFailed(
                        "Package symbolic link does not resolve to a regular file: \(url.lastPathComponent)")
                }
            } else {
                guard values.isRegularFile == true else {
                    throw StoreError.signingFailed(
                        "Unsupported special file in staged package: \(url.lastPathComponent)")
                }
                imageURL = url
            }
            let path = imageURL.standardizedFileURL.path
            guard seenPaths.insert(path).inserted else { continue }
            let handle: FileHandle
            do { handle = try FileHandle(forReadingFrom: imageURL) } catch {
                throw StoreError.signingFailed(
                    "Could not read staged package member \(url.lastPathComponent): \(error.localizedDescription)")
            }
            let head: Data
            do {
                head = try handle.read(upToCount: 4) ?? Data()
                try handle.close()
            } catch {
                try? handle.close()
                throw StoreError.signingFailed(
                    "Could not inspect staged package member \(url.lastPathComponent): \(error.localizedDescription)")
            }
            if MachOFatImage.isFatContainer(head),
                Array(head.prefix(4)) != [0xCA, 0xFE, 0xBA, 0xBE]
            {
                throw StoreError.signingFailed(
                    "Unsupported universal Mach-O byte order or width in \(url.lastPathComponent); only FAT_MAGIC containers can be signed."
                )
            }
            if MachOImage.looksLikeMachO(head) {
                results.append(imageURL)
            }
        }
        return results.sorted { $0.path < $1.path }
    }

    /// Reads every nested app/appex identifier after package edits, so
    /// staged verification covers PlugIns, Watch apps, and App Clips without
    /// rejecting an explicitly removed component.
    static func nestedAppBundleIdentifiers(in appDirectory: URL) throws -> [String] {
        var identifiers = Set<String>()
        for nestedBundle in try nestedAppBundles(in: appDirectory) {
            let infoURL = nestedBundle.appendingPathComponent("Info.plist")
            let data: Data
            do { data = try Data(contentsOf: infoURL) } catch {
                throw StoreError.signingFailed(
                    "Could not inspect nested app bundle at \(infoURL.path): \(error.localizedDescription)")
            }
            guard
                let info = try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil) as? [String: Any],
                let identifier = info["CFBundleIdentifier"] as? String,
                BundleIdentifierPolicy.isValid(identifier), identifiers.insert(identifier).inserted
            else {
                throw StoreError.signingFailed(
                    "Nested app bundle metadata is invalid or duplicated: \(infoURL.path)")
            }
        }
        return identifiers.sorted()
    }

    /// Embeds the selected provisioning profile into the main app and every
    /// independently provisioned nested app/appex bundle.
    static func embedProfiles(
        in appDirectory: URL,
        mainProfile: ProvisioningProfile,
        extensionProfiles: [ProvisioningProfile],
        identity: PKCS12Identity,
        deviceUDID: String?,
        profileAssignments: [String: String] = [:]
    ) throws -> [String: Data] {
        let mainURL = appDirectory.appendingPathComponent("embedded.mobileprovision")
        try mainProfile.rawData.write(to: mainURL, options: .atomic)
        var embedded: [String: Data] = [:]
        let mainInfoURL = appDirectory.appendingPathComponent("Info.plist")
        let mainInfoData = try Data(contentsOf: mainInfoURL)
        guard
            let mainInfo =
                (try? PropertyListSerialization.propertyList(
                    from: mainInfoData, options: [], format: nil)) as? [String: Any],
            let mainIdentifier = mainInfo["CFBundleIdentifier"] as? String
        else { throw StoreError.signingFailed("Main app metadata has no bundle identifier.") }
        guard BundleIdentifierPolicy.isValid(mainIdentifier),
            mainProfile.covers(bundleIdentifier: mainIdentifier)
        else {
            throw StoreError.profileUnavailable(
                "the selected main profile does not cover bundle \(mainIdentifier)")
        }
        try SigningEligibility.validateTeam(
            identity: identity, profile: mainProfile, deviceUDID: deviceUDID)
        embedded[mainIdentifier] = mainProfile.rawData
        for nestedBundle in try nestedAppBundles(in: appDirectory) {
            let infoURL = nestedBundle.appendingPathComponent("Info.plist")
            let data: Data
            do { data = try Data(contentsOf: infoURL) } catch {
                throw StoreError.signingFailed(
                    "Nested app bundle metadata is missing: \(infoURL.path)")
            }
            guard
                let info =
                    (try? PropertyListSerialization.propertyList(
                        from: data, options: [], format: nil)) as? [String: Any],
                let identifier = info["CFBundleIdentifier"] as? String,
                BundleIdentifierPolicy.isValid(identifier), embedded[identifier] == nil
            else {
                throw StoreError.signingFailed(
                    "Nested app bundle metadata is invalid or duplicated: \(infoURL.path)")
            }
            let selected = try SigningEligibility.assignedProfile(
                for: identifier,
                among: extensionProfiles,
                selectedUUID: profileAssignments[identifier],
                excludingUUID: mainProfile.uuid)
            try SigningEligibility.validateTeam(
                identity: identity, profile: selected, deviceUDID: deviceUDID)
            try selected.rawData.write(
                to: nestedBundle.appendingPathComponent("embedded.mobileprovision"),
                options: .atomic)
            embedded[identifier] = selected.rawData
        }
        return embedded
    }

    /// Returns every nested app and appex bundle, including Watch and
    /// App Clip layouts, so each executable receives its own authorized
    /// profile before any code is signed.
    static func nestedAppBundles(in appDirectory: URL) throws -> [URL] {
        guard
            let enumerator = FileManager.default.enumerator(
                at: appDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [])
        else {
            throw StoreError.signingFailed("Could not enumerate nested app bundles.")
        }
        let rootPath = appDirectory.standardizedFileURL.path
        var bundles: [URL] = []
        for case let url as URL in enumerator {
            guard ["app", "appex"].contains(url.pathExtension) else { continue }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else {
                throw StoreError.signingFailed("A nested app bundle is a symbolic link: \(url.lastPathComponent)")
            }
            guard values.isDirectory == true else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else {
                throw StoreError.signingFailed("A nested app bundle escaped the staged app directory.")
            }
            bundles.append(url)
        }
        return bundles.sorted { $0.path < $1.path }
    }

    // MARK: - Bundle discovery

    static func validateCodeBundleMetadata(
        in appDirectory: URL,
        signedIdentifier: String
    ) throws {
        _ = try collectCodeBundles(
            appDirectory: appDirectory,
            signedIdentifier: signedIdentifier)
    }

    private static func collectCodeBundles(
        appDirectory: URL,
        signedIdentifier: String
    ) throws -> [CodeBundle] {
        let manager = FileManager.default
        var bundles: [CodeBundle] = []

        func makeBundle(directory: URL, depth: Int, identifier: String?) throws -> CodeBundle {
            let infoURL = directory.appendingPathComponent("Info.plist")
            let data: Data
            let plist: [String: Any]
            do {
                data = try Data(contentsOf: infoURL)
                guard
                    let parsed = try PropertyListSerialization.propertyList(
                        from: data, options: [], format: nil) as? [String: Any]
                else { throw StoreError.signingFailed("Info.plist is not a dictionary") }
                plist = parsed
            } catch {
                throw StoreError.signingFailed(
                    "Could not read code bundle metadata at \(infoURL.path): \(error.localizedDescription)")
            }
            let name = directory.lastPathComponent
            let executable = plist["CFBundleExecutable"] as? String
            let requiresExecutable = [".app", ".appex", ".framework", ".xctest", ".xpc"]
                .contains(where: { name.hasSuffix($0) })
            guard let bundleID = (plist["CFBundleIdentifier"] as? String) ?? identifier,
                BundleIdentifierPolicy.isValid(bundleID)
            else {
                throw StoreError.signingFailed(
                    "Code bundle has missing or invalid CFBundleIdentifier metadata: \(directory.path)")
            }
            if requiresExecutable {
                guard let executable, !executable.isEmpty,
                    !executable.contains("/"), !executable.contains("\\"),
                    executable != ".", executable != ".."
                else {
                    throw StoreError.signingFailed(
                        "Code bundle has missing or unsafe CFBundleExecutable metadata: \(directory.lastPathComponent)")
                }
                let executableURL = directory.appendingPathComponent(executable)
                let resolvedExecutable = executableURL.resolvingSymlinksInPath().standardizedFileURL
                let bundlePath = directory.resolvingSymlinksInPath().standardizedFileURL.path
                let executableValues: URLResourceValues
                do {
                    executableValues = try resolvedExecutable.resourceValues(
                        forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                } catch {
                    throw StoreError.signingFailed(
                        "Code bundle executable is missing or unreadable: \(directory.lastPathComponent)")
                }
                guard executableValues.isRegularFile == true,
                    executableValues.isSymbolicLink != true,
                    resolvedExecutable.path.hasPrefix(bundlePath + "/")
                else {
                    throw StoreError.signingFailed(
                        "Code bundle executable is missing or escapes its bundle: \(directory.lastPathComponent)")
                }
            }
            return CodeBundle(
                directory: directory, depth: depth,
                executableName: executable,
                identifier: bundleID,
                requiresExecutable: requiresExecutable,
                isAppBundle: name.hasSuffix(".app")
                    || name.hasSuffix(".appex"))
        }

        // The root bundle signs under the identifier the edits left.
        let root = try makeBundle(
            directory: appDirectory, depth: 0,
            identifier: signedIdentifier)
        bundles.append(root)

        guard
            let enumerator = manager.enumerator(
                at: appDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [])
        else { throw StoreError.signingFailed("Could not enumerate nested code bundles.") }
        let rootPath = appDirectory.standardizedFileURL.path
        for case let url as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(
                    forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            } catch {
                throw StoreError.signingFailed(
                    "Could not inspect nested signing bundle at \(url.lastPathComponent): \(error.localizedDescription)")
            }
            guard values.isDirectory == true,
                CodeResourcesBuilder.isCodeBundleDirectory(url.lastPathComponent)
            else { continue }
            guard values.isSymbolicLink != true else {
                throw StoreError.signingFailed(
                    "A code bundle directory cannot be a symbolic link: \(url.lastPathComponent)")
            }
            // A `.bundle` whose directory carries no Info.plist is a resource
            // directory, not nested code. The platform signer seals it with the
            // bundle that contains it and signs any Mach-O inside it as a loose
            // image of that bundle, so requiring metadata here rejected valid
            // packages. Every other code suffix still requires its Info.plist:
            // an app, extension, framework, XPC service or test bundle without
            // one is genuinely malformed.
            if url.pathExtension == "bundle",
                !manager.fileExists(
                    atPath: url.appendingPathComponent("Info.plist").path)
            {
                continue
            }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else { continue }
            let depth = path.dropFirst(rootPath.count + 1)
                .split(separator: "/").count
            bundles.append(
                try makeBundle(
                    directory: url, depth: depth,
                    identifier: nil))
        }
        var seenIdentifiers = Set<String>()
        for bundle in bundles {
            guard seenIdentifiers.insert(bundle.identifier).inserted else {
                throw StoreError.signingFailed(
                    "Duplicate nested code bundle identifier: \(bundle.identifier)")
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
    private static func sealBundle(
        _ bundle: CodeBundle,
        cancellationCheck: () throws -> Void
    ) throws -> Data {
        let manager = FileManager.default
        let signatureDirectory = bundle.directory
            .appendingPathComponent("_CodeSignature")
        try? manager.removeItem(at: signatureDirectory)
        let seal = try CodeResourcesBuilder.build(
            bundleDirectory: bundle.directory,
            mainExecutableName: bundle.executableName,
            cancellationCheck: cancellationCheck)
        try manager.createDirectory(
            at: signatureDirectory,
            withIntermediateDirectories: true)
        try seal.write(
            to:
                signatureDirectory
                .appendingPathComponent("CodeResources"), options: .atomic)
        return Data(SHA256.hash(seal))
    }

    // MARK: - Contexts

    struct AppExecutableAuthorization {
        let profile: ProvisioningProfile
        let entitlements: [String: Any]
    }

    /// Resolves the profile and entitlement grant for one app executable.
    /// Both profile embedding and signing preflight use the same assigned UUID;
    /// the main executable is deliberately pinned to the selected main profile.
    static func appExecutableAuthorization(
        for bundleIdentifier: String,
        isMainBundle: Bool,
        mainProfile: ProvisioningProfile,
        extensionProfiles: [ProvisioningProfile],
        profileAssignments: [String: String],
        requestedEntitlements: [String: Any],
        increaseMemoryLimit: Bool,
        appGroups: Set<String>?,
        freeAppleAccount: Bool = false
    ) throws -> AppExecutableAuthorization {
        let selectedProfile: ProvisioningProfile
        if isMainBundle {
            selectedProfile = mainProfile
        } else {
            selectedProfile = try SigningEligibility.assignedProfile(
                for: bundleIdentifier,
                among: extensionProfiles,
                selectedUUID: profileAssignments[bundleIdentifier],
                excludingUUID: mainProfile.uuid)
        }
        // A paid package signed for a free account asks for capabilities the
        // personal team cannot be issued. They are removed here — with a reason
        // for each — so the policy below refuses only what is genuinely wrong
        // instead of everything a free profile happens not to carry.
        var requested = requestedEntitlements
        if freeAppleAccount {
            let sanitized = FreeAccountEntitlementSanitizer().sanitize(
                EntitlementOverrides(requestedEntitlements),
                profileGrants: Set(selectedProfile.entitlements.keys))
            if let values = try? sanitized.entitlements.propertyListValues() {
                requested = values
            }
        }
        let entitlements = try EntitlementsPolicy.resolve(
            profile: selectedProfile,
            bundleIdentifier: bundleIdentifier,
            requested: requested,
            increaseMemoryLimit: increaseMemoryLimit,
            appGroups: appGroups)
        return AppExecutableAuthorization(
            profile: selectedProfile,
            entitlements: entitlements)
    }

    /// Reads the bundle metadata that contributes to CodeDirectory special
    /// slot 1. A missing or unreadable Info.plist must not silently turn into
    /// an unsigned slot: callers fail before writing a signature that omits it.
    static func infoPlistData(for bundleDirectory: URL) throws -> Data {
        let infoURL = bundleDirectory.appendingPathComponent("Info.plist")
        do {
            return try Data(contentsOf: infoURL)
        } catch {
            throw StoreError.signingFailed(
                "Could not read code bundle metadata at \(infoURL.path): \(error.localizedDescription)")
        }
    }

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
                let authorization = try appExecutableAuthorization(
                    for: isRoot ? signedIdentifier : bundle.identifier,
                    isMainBundle: isRoot,
                    mainProfile: profile,
                    extensionProfiles: request.extensionProfiles,
                    profileAssignments: request.profileAssignments,
                    requestedEntitlements: requestedEntitlements,
                    increaseMemoryLimit: request.increaseMemoryLimit,
                    appGroups: request.appGroups,
                    freeAppleAccount: request.freeAppleAccount)
                if isRoot {
                    // Main executable: preserve the identity selected by the
                    // edits, but derive grants only from the main profile.
                    identifier = request.identifierOverride ?? signedIdentifier
                }
                entitlements = authorization.entitlements
            }
            let infoPlist = try infoPlistData(for: bundle.directory)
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
            guard MachOImage.looksLikeMachO(originalData) else { return }
            if MachOFatImage.isFatContainer(originalData) {
                guard MachOFatImage.looksLikeFat(originalData) else {
                    throw StoreError.signingFailed(
                        "Malformed or unsupported universal Mach-O container: \(url.lastPathComponent)")
                }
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
                guard !patches.isEmpty else {
                    throw StoreError.signingFailed("universal image has no slices: \(url.lastPathComponent)")
                }
                try MachOFatImage.reassemble(patches).write(to: url, options: .atomic)
                return
            }
            guard
                let signed = try signThin(
                    originalData,
                    named: url.lastPathComponent,
                    context: context, request: request)
            else {
                throw StoreError.signingFailed(
                    "Malformed or unsupported Mach-O image: \(url.lastPathComponent)")
            }
            try signed.write(to: url, options: .atomic)
        }

        /// Signs one thin image and returns its bytes. Returns nil when the
        /// file is not a Mach-O; throws when a recognized image is malformed,
        /// unsupported, encrypted, or cannot produce a converged signature.
        private static func signThin(
            _ originalData: Data, named name: String,
            context: ImageContext,
            request: SigningRequest
        ) throws -> Data? {
            let image: MachOImage
            do {
                image = try MachOImage(data: originalData)
            } catch let error as MachOImage.MachOError {
                switch error {
                case .universalUnsupported:
                    throw StoreError.signingFailed(
                        "universal binaries cannot be signed: " + name)
                case .malformedCodeSignatureCommand, .duplicateCodeSignature,
                    .invalidCodeSignatureRange, .unsupportedCodeSignatureSize:
                    throw StoreError.signingFailed(
                        "unsupported existing code-signature slot in \(name): \(error.localizedDescription)")
                case .notMachO:
                    if MachOImage.looksLikeMachO(originalData) {
                        throw StoreError.signingFailed(
                            "unsupported thin Mach-O width or byte order in \(name): \(error.localizedDescription)")
                    }
                    return nil
                default:
                    throw StoreError.signingFailed(
                        "Malformed or unsupported Mach-O image \(name): \(error.localizedDescription)")
                }
            } catch {
                throw StoreError.signingFailed(
                    "Could not parse Mach-O image \(name): \(error.localizedDescription)")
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
