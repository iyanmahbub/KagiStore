//
//  PackageInjector.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Where an injected dylib is placed inside the app bundle and how the
/// main executable references it.
public struct InjectionOptions: Sendable, Codable, Equatable {
    public enum LoadPath: String, Sendable, Codable, CaseIterable {
        case executablePath = "@executable_path"
        case rpath = "@rpath"
    }

    public enum Folder: String, Sendable, Codable, CaseIterable {
        case root = "/"
        case frameworks = "/Frameworks/"
        case custom = "Custom"
    }

    public var loadPath: LoadPath
    public var folder: Folder
    public var customRelativePath: String?
    public var customPathsByPayload: [String: String]?
    /// Basenames explicitly disabled for this signing run.
    public var disabledPayloadNames: Set<String>?
    /// Optional extension bundle names per payload; absent means all discovered extensions.
    public var extensionTargetsByPayload: [String: [String]]?
    public var injectIntoExtensions: Bool
    public var removeLoadCommands: [String]

    public init(
        loadPath: LoadPath = .executablePath,
        folder: Folder = .frameworks,
        customRelativePath: String? = nil,
        customPathsByPayload: [String: String]? = nil,
        disabledPayloadNames: Set<String>? = nil,
        extensionTargetsByPayload: [String: [String]]? = nil,
        injectIntoExtensions: Bool = false,
        removeLoadCommands: [String] = []
    ) {
        self.loadPath = loadPath
        self.folder = folder
        self.customRelativePath = customRelativePath
        self.customPathsByPayload = customPathsByPayload
        self.disabledPayloadNames = disabledPayloadNames
        self.extensionTargetsByPayload = extensionTargetsByPayload
        self.injectIntoExtensions = injectIntoExtensions
        self.removeLoadCommands = removeLoadCommands
    }
}

/// Preflight findings for an explicitly selected injection set. Architecture
/// blockers fail injection; unresolved non-system dependencies remain warnings
/// because a package's runtime environment cannot be proven from static files.
public struct PackageInjectionReview: Sendable, Equatable {
    public let targetArchitecture: String
    public let payloadArchitectures: [String]
    public let blockers: [String]
    public let dependencyWarnings: [String]
    /// Selected Debian packages in dependency-first order, when known.
    public let resolvedPackageOrder: [String]

    public var canInject: Bool { blockers.isEmpty }

    public init(
        targetArchitecture: String, payloadArchitectures: [String],
        blockers: [String], dependencyWarnings: [String],
        resolvedPackageOrder: [String] = []
    ) {
        self.targetArchitecture = targetArchitecture
        self.payloadArchitectures = payloadArchitectures
        self.blockers = blockers
        self.dependencyWarnings = dependencyWarnings
        self.resolvedPackageOrder = resolvedPackageOrder
    }
}

/// Bounded pre-signing injection. Payloads are reviewed before any destination
/// is touched, the app bundle is edited in a sibling staging copy, and existing
/// files are never overwritten. This supports thin 64-bit Mach-O targets only;
/// universal images and unknown dependency/runtime behavior remain unsupported.
public struct PackageInjector: Sendable {
    public enum InjectionError: Error, Equatable, LocalizedError {
        case notAnAppBundle
        case missingExecutable
        case noRoomForLoadCommand(String)
        case unsafeSymlinkTarget(String)
        case unsupportedPayload(String)
        case unsafePayload(String)
        case destinationCollision(String)
        case incompatibleArchitecture(payload: String, target: String)
        case malformedMachO(String)
        case noDylibPayload
        case preflightFailed([String])
        case transactionFailed(String)
        case missingRunPath(String)

        public var errorDescription: String? {
            switch self {
            case .notAnAppBundle: "The target is not a readable app bundle."
            case .missingExecutable: "The target app or one selected extension has no readable executable."
            case .noRoomForLoadCommand(let name): "The executable has no safe load-command padding for \(name)."
            case .unsafeSymlinkTarget(let path): "The tweak archive contains an unsafe symbolic link: \(path)."
            case .unsupportedPayload(let name):
                "Unsupported injection payload: \(name). Choose a thin 64-bit dylib, framework, resource .bundle, compatible .appex, or supported .deb."
            case .unsafePayload(let name): "The injection payload is not a bounded regular file or safe framework: \(name)."
            case .destinationCollision(let path):
                "Injection would overwrite an existing app file: \(path). Remove or rename the conflict explicitly first."
            case .incompatibleArchitecture(let payload, let target):
                "Payload architecture \(payload) does not match target architecture \(target)."
            case .malformedMachO(let path): "A valid thin 64-bit Mach-O could not be inspected: \(path)."
            case .noDylibPayload: "No supported tweak payload was found in the selected payloads."
            case .preflightFailed(let findings): findings.joined(separator: " ")
            case .transactionFailed(let reason): "The staged injection could not be published safely: \(reason)"
            case .missingRunPath(let path):
                "The executable has no LC_RPATH entry that resolves \(path); choose @executable_path or use an app with a matching run path."
            }
        }
    }

    private struct PreparedPayload {
        let url: URL
        let isFramework: Bool
        let isResourceBundle: Bool
        let isAppExtension: Bool

        init(
            url: URL, isFramework: Bool, isResourceBundle: Bool = false,
            isAppExtension: Bool = false
        ) {
            self.url = url
            self.isFramework = isFramework
            self.isResourceBundle = isResourceBundle
            self.isAppExtension = isAppExtension
        }
    }

    private struct PayloadBatch {
        let payloads: [PreparedPayload]
        let scratchDirectory: URL?
        let debPackages: [DebPackageMetadata]
    }

    public var options: InjectionOptions

    public init(options: InjectionOptions = InjectionOptions()) {
        self.options = options
    }

    /// Performs a read-only preflight. It detects target/payload architecture
    /// mismatch, name collisions, malformed images and unresolved non-system
    /// dependencies. Dependency warnings are not runtime compatibility claims.
    public func review(payloads: [URL], into appDirectory: URL) throws -> PackageInjectionReview {
        try Self.validateTree(
            appDirectory, maximumFileCount: 100_000,
            maximumEntryBytes: 1_073_741_824, maximumTotalBytes: 4_294_967_296)
        let batch = try preparePayloads(payloads)
        defer { if let scratch = batch.scratchDirectory { try? FileManager.default.removeItem(at: scratch) } }
        let target = try targetExecutable(in: appDirectory)
        let targetImage = try readImage(at: target)
        guard targetImage.fileType == 2 else {
            throw InjectionError.malformedMachO("target executable is not MH_EXECUTE")
        }
        let targetArchitecture = targetImage.architectureName
        var blockers: [String] = []
        var payloadArchitectures: [String] = []
        var dependencyWarnings = Set<String>()
        var destinationPaths = Set<String>()
        let targetImages = try extensionExecutables(in: appDirectory, main: target)
        let hostBundleIdentifier = Bundle(url: appDirectory)?.bundleIdentifier
        var resolvedExtensionIdentifiers = Set(
            targetImages.compactMap {
                Bundle(url: $0.deletingLastPathComponent())?.bundleIdentifier
            })

        for payload in batch.payloads {
            let destination = try destinationURL(for: payload, in: appDirectory)
            let canonicalDestination = destination.standardizedFileURL.path
                .precomposedStringWithCanonicalMapping.lowercased()
            if !destinationPaths.insert(canonicalDestination).inserted
                || FileManager.default.fileExists(atPath: destination.path)
            {
                blockers.append("Injection destination already exists or is duplicated: \(destination.lastPathComponent).")
            }

            if payload.isAppExtension {
                guard let bundle = Bundle(url: payload.url),
                    let info = bundle.infoDictionary,
                    info["CFBundlePackageType"] as? String == "XPC!",
                    let extensionPoint = (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String,
                    !extensionPoint.isEmpty,
                    let hostBundleIdentifier,
                    let extensionIdentifier = bundle.bundleIdentifier,
                    extensionIdentifier.hasPrefix(hostBundleIdentifier + "."),
                    extensionIdentifier != hostBundleIdentifier,
                    resolvedExtensionIdentifiers.insert(extensionIdentifier).inserted,
                    let executable = bundle.executableURL
                else {
                    blockers.append(
                        "\(payload.url.lastPathComponent) is not a compatible, uniquely identified app extension for this host app.")
                    continue
                }
                let image = try readImage(at: executable)
                guard image.fileType == 2 else {
                    blockers.append("\(payload.url.lastPathComponent) executable is not MH_EXECUTE.")
                    continue
                }
                let architecture = image.architectureName
                payloadArchitectures.append("\(payload.url.lastPathComponent): \(architecture)")
                if architecture.hasPrefix("cpu-") || architecture != targetArchitecture {
                    blockers.append("\(payload.url.lastPathComponent) is \(architecture); target is \(targetArchitecture).")
                }
                for dependency in image.dylibDependencies where !isSystemDependency(dependency) {
                    dependencyWarnings.insert(
                        "\(payload.url.lastPathComponent) has non-system dependency \(dependency); static resolution is unverified.")
                }
                dependencyWarnings.insert(
                    "Embedded extension \(extensionIdentifier) needs its own matching provisioning profile and authorized entitlements.")
                continue
            }

            if payload.isResourceBundle {
                guard let bundle = Bundle(url: payload.url),
                    bundle.infoDictionary?["CFBundlePackageType"] as? String == "BNDL"
                else {
                    blockers.append("\(payload.url.lastPathComponent) has no valid BNDL Info.plist.")
                    continue
                }
                if let executable = bundle.executableURL {
                    let image = try readImage(at: executable)
                    guard image.fileType == 8 || image.fileType == 6 else {
                        blockers.append("\(payload.url.lastPathComponent) executable is neither MH_BUNDLE nor MH_DYLIB.")
                        continue
                    }
                    let architecture = image.architectureName
                    payloadArchitectures.append("\(payload.url.lastPathComponent): \(architecture)")
                    if architecture.hasPrefix("cpu-") || architecture != targetArchitecture {
                        blockers.append("\(payload.url.lastPathComponent) is \(architecture); target is \(targetArchitecture).")
                    }
                    for dependency in image.dylibDependencies where !isSystemDependency(dependency) {
                        dependencyWarnings.insert(
                            "\(payload.url.lastPathComponent) has non-system dependency \(dependency); static resolution is unverified.")
                    }
                }
                continue
            }

            if options.loadPath == .rpath,
                !payload.isResourceBundle,
                rpathReference(for: destination, appDirectory: appDirectory, mainExecutable: target) == nil
            {
                throw InjectionError.missingRunPath(destination.lastPathComponent)
            }
            let executable = try payloadExecutable(payload)
            let image = try readImage(at: executable)
            guard image.fileType == 6 else {
                blockers.append("\(payload.url.lastPathComponent) is not an MH_DYLIB image.")
                continue
            }
            let architecture = image.architectureName
            payloadArchitectures.append("\(payload.url.lastPathComponent): \(architecture)")
            if architecture.hasPrefix("cpu-") || architecture != targetArchitecture {
                blockers.append("\(payload.url.lastPathComponent) is \(architecture); target is \(targetArchitecture).")
            }
            for dependency in image.dylibDependencies where !isSystemDependency(dependency) {
                dependencyWarnings.insert(
                    "\(payload.url.lastPathComponent) has non-system dependency \(dependency); static resolution is unverified.")
            }
        }

        if options.injectIntoExtensions {
            let discoveredExtensionNames = Set(
                targetImages.map {
                    $0.deletingLastPathComponent().lastPathComponent
                })
            for payload in batch.payloads where !payload.isResourceBundle && !payload.isAppExtension {
                if let selected = options.extensionTargetsByPayload?[payload.url.lastPathComponent] {
                    for name in selected where !discoveredExtensionNames.contains(name) {
                        blockers.append("Selected extension \(name) for \(payload.url.lastPathComponent) is not present in the target app.")
                    }
                }
            }
            for extensionExecutable in targetImages {
                let extensionName = extensionExecutable.deletingLastPathComponent().lastPathComponent
                let extensionImage = try readImage(at: extensionExecutable)
                if extensionImage.fileType != 2 {
                    blockers.append("Selected extension executable \(extensionExecutable.lastPathComponent) is not MH_EXECUTE.")
                }
                if extensionImage.architectureName != targetArchitecture {
                    blockers.append(
                        "Selected extension \(extensionExecutable.lastPathComponent) is \(extensionImage.architectureName), not \(targetArchitecture)."
                    )
                }
                for payload in batch.payloads where !payload.isResourceBundle && !payload.isAppExtension {
                    if let selected = options.extensionTargetsByPayload?[payload.url.lastPathComponent],
                        !selected.contains(extensionName)
                    {
                        continue
                    }
                    let image = try readImage(at: payloadExecutable(payload))
                    if image.architectureName != extensionImage.architectureName {
                        blockers.append(
                            "\(payload.url.lastPathComponent) cannot be linked into extension \(extensionExecutable.lastPathComponent).")
                    }
                }
            }
        }

        let packageResolution = DebDependencyResolver.resolve(batch.debPackages)
        if !packageResolution.installationOrder.isEmpty {
            dependencyWarnings.insert(
                "Selected .deb dependency order: \(packageResolution.installationOrder.joined(separator: " → ")).")
        }
        for finding in packageResolution.findings {
            switch finding.kind {
            case .missingDependency:
                dependencyWarnings.insert(finding.message)
            case .conflict, .dependencyCycle, .duplicatePackage:
                blockers.append(finding.message)
            }
        }

        return PackageInjectionReview(
            targetArchitecture: targetArchitecture,
            payloadArchitectures: Self.boundedFindings(payloadArchitectures.sorted()),
            blockers: Self.boundedFindings(Array(Set(blockers)).sorted()),
            dependencyWarnings: Self.boundedFindings(dependencyWarnings.sorted()),
            resolvedPackageOrder: packageResolution.installationOrder)
    }

    /// Injects reviewed payloads into a staging copy, then swaps the completed
    /// bundle into place. A failed preflight, copy, link or cancellation leaves
    /// the original app directory unchanged.
    @discardableResult
    public func inject(payloads: [URL], into appDirectory: URL) throws -> [String] {
        let activePayloads = payloads.filter {
            !(options.disabledPayloadNames?.contains($0.lastPathComponent) ?? false)
        }
        if activePayloads.isEmpty && options.removeLoadCommands.isEmpty { return [] }
        let review = try review(payloads: payloads, into: appDirectory)
        guard review.canInject else { throw InjectionError.preflightFailed(review.blockers) }
        try Task.checkCancellation()
        guard appDirectory.isFileURL,
            let values = try? appDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            values.isDirectory == true, values.isSymbolicLink != true
        else { throw InjectionError.notAnAppBundle }

        let manager = FileManager.default
        let parent = appDirectory.deletingLastPathComponent()
        let transactionRoot = parent.appendingPathComponent(".kagi-inject-\(UUID().uuidString)", isDirectory: true)
        let stagedApp = transactionRoot.appendingPathComponent(appDirectory.lastPathComponent, isDirectory: true)
        let backupApp = transactionRoot.appendingPathComponent("original.bundle", isDirectory: true)
        try manager.createDirectory(at: transactionRoot, withIntermediateDirectories: false)
        var preserveRecoveryCopy = false
        defer {
            if !preserveRecoveryCopy { try? manager.removeItem(at: transactionRoot) }
        }
        do {
            try manager.copyItem(at: appDirectory, to: stagedApp)
            let changed = try injectInPlace(payloads: payloads, into: stagedApp)
            try Task.checkCancellation()
            try manager.moveItem(at: appDirectory, to: backupApp)
            do {
                try manager.moveItem(at: stagedApp, to: appDirectory)
            } catch {
                do {
                    try manager.moveItem(at: backupApp, to: appDirectory)
                } catch let restoreError {
                    preserveRecoveryCopy = true
                    throw InjectionError.transactionFailed(
                        "publication failed (\(error.localizedDescription)); original bundle preserved at \(backupApp.path) because rollback failed (\(restoreError.localizedDescription))"
                    )
                }
                throw error
            }
            try? manager.removeItem(at: backupApp)
            return changed
        } catch let error as InjectionError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw InjectionError.transactionFailed(error.localizedDescription)
        }
    }

    private func injectInPlace(payloads: [URL], into appDirectory: URL) throws -> [String] {
        let fileManager = FileManager.default
        guard let bundle = Bundle(url: appDirectory),
            let mainExecutable = bundle.executableURL
        else { throw InjectionError.notAnAppBundle }

        let batch = try preparePayloads(payloads)
        defer { if let scratch = batch.scratchDirectory { try? fileManager.removeItem(at: scratch) } }

        var linkPaths: [String] = []
        var copiedDylibs: [URL] = []
        for payload in batch.payloads {
            try Task.checkCancellation()
            let url = payload.url
            let destination = try destinationURL(for: payload, in: appDirectory)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: url, to: destination)
            if payload.isAppExtension {
                linkPaths.append("PlugIns/\(url.lastPathComponent) (embedded extension)")
                continue
            }
            if payload.isResourceBundle {
                linkPaths.append("resource bundle: \(url.lastPathComponent)")
            } else if payload.isFramework {
                let executable = try payloadExecutable(.init(url: destination, isFramework: true))
                copiedDylibs.append(executable)
            } else {
                copiedDylibs.append(destination)
            }
        }

        if !options.removeLoadCommands.isEmpty {
            let removals = Set(options.removeLoadCommands)
            for executable in try executableImages(in: appDirectory, main: mainExecutable) {
                try Task.checkCancellation()
                var image = try readImage(at: executable)
                image.removeLoadDylib(matching: removals)
                try image.data.write(to: executable, options: .atomic)
            }
        }

        for dylib in copiedDylibs {
            try Task.checkCancellation()
            let name = dylib.lastPathComponent
            let reference = try loadReference(
                for: dylib, appDirectory: appDirectory, mainExecutable: mainExecutable)
            do {
                var image = try readImage(at: mainExecutable)
                try image.addLoadDylib(reference)
                try image.data.write(to: mainExecutable, options: .atomic)
            } catch let error as InjectionError {
                throw error
            } catch {
                throw InjectionError.noRoomForLoadCommand(name)
            }
            linkPaths.append(name)
            let linkedImage = try readImage(at: mainExecutable)
            guard linkedImage.dylibLoadPaths.contains(reference) else {
                throw InjectionError.transactionFailed("main executable did not retain load command \(reference)")
            }
            let copiedImage = try readImage(at: dylib)
            guard copiedImage.fileType == 6 else {
                throw InjectionError.malformedMachO("copied payload is not an MH_DYLIB: \(name)")
            }
        }

        if options.injectIntoExtensions, !copiedDylibs.isEmpty {
            for extensionExecutable in try extensionExecutables(in: appDirectory, main: mainExecutable) {
                let extensionName = extensionExecutable.deletingLastPathComponent().lastPathComponent
                for dylib in copiedDylibs {
                    let sourcePayloadName =
                        dylib.pathExtension.lowercased() == "dylib"
                        ? dylib.lastPathComponent
                        : dylib.deletingLastPathComponent().lastPathComponent
                    if let selected = options.extensionTargetsByPayload?[sourcePayloadName],
                        !selected.contains(extensionName)
                    {
                        continue
                    }
                    try Task.checkCancellation()
                    let reference = try extensionReference(
                        for: dylib, appDirectory: appDirectory,
                        extensionExecutable: extensionExecutable)
                    do {
                        var image = try readImage(at: extensionExecutable)
                        try image.addLoadDylib(reference)
                        try image.data.write(to: extensionExecutable, options: .atomic)
                        let linkedExtension = try readImage(at: extensionExecutable)
                        guard linkedExtension.dylibLoadPaths.contains(reference) else {
                            throw InjectionError.transactionFailed(
                                "extension executable did not retain load command \(reference)")
                        }
                    } catch let error as InjectionError {
                        throw error
                    } catch {
                        throw InjectionError.noRoomForLoadCommand(
                            "\(extensionExecutable.lastPathComponent)/\(dylib.lastPathComponent)")
                    }
                }
            }
        }
        return linkPaths
    }

    private static func boundedFindings(_ values: [String], maximum: Int = 100) -> [String] {
        guard values.count > maximum else { return values }
        return Array(values.prefix(maximum)) + ["\(values.count - maximum) additional finding(s) omitted."]
    }

    private func preparePayloads(_ urls: [URL]) throws -> PayloadBatch {
        guard !urls.isEmpty else { throw InjectionError.noDylibPayload }
        let activeURLs = urls.filter {
            !(options.disabledPayloadNames?.contains($0.lastPathComponent) ?? false)
        }
        if activeURLs.isEmpty {
            return PayloadBatch(payloads: [], scratchDirectory: nil, debPackages: [])
        }
        var prepared: [PreparedPayload] = []
        var debPackages: [DebPackageMetadata] = []
        var scratch: URL?
        do {
            for url in activeURLs {
                try Task.checkCancellation()
                switch url.pathExtension.lowercased() {
                case "dylib":
                    try Self.requireRegularFile(url)
                    prepared.append(.init(url: url, isFramework: false))
                case "framework":
                    try Self.validateTree(url)
                    prepared.append(.init(url: url, isFramework: true))
                case "deb":
                    try Self.requireRegularFile(url, maximumBytes: 256 * 1_024 * 1_024)
                    if scratch == nil {
                        let directory = FileManager.default.temporaryDirectory
                            .appendingPathComponent(
                                "KagiStore-inject-\(UUID().uuidString)", isDirectory: true)
                        try FileManager.default.createDirectory(
                            at: directory, withIntermediateDirectories: false)
                        scratch = directory
                    }
                    guard let root = scratch else { throw InjectionError.noDylibPayload }
                    let archiveData = try Data(contentsOf: url, options: [.mappedIfSafe])
                    debPackages.append(try DebPackageMetadata.read(from: archiveData))
                    let entries = try DebArchive.entries(from: archiveData)

                    // Debian tweak packages may ship standalone dylibs or complete
                    // framework/resource-bundle trees. Reconstruct only those
                    // explicitly recognized payload roots; never install arbitrary
                    // filesystem paths or execute maintainer scripts.
                    var discoveredRoots = Set<String>()
                    for entry in entries {
                        try Task.checkCancellation()
                        guard ArchivePathGuard.isSafe(entry.path) else {
                            throw InjectionError.unsafePayload(entry.path)
                        }
                        let components = entry.path.split(separator: "/").map(String.init)
                        for index in components.indices {
                            let component = components[index]
                            let ext = (component as NSString).pathExtension.lowercased()
                            if ext == "framework" || ext == "bundle" || ext == "appex" {
                                discoveredRoots.insert(components[...index].joined(separator: "/"))
                            }
                        }
                    }
                    let orderedRoots = discoveredRoots.sorted {
                        let leftDepth = $0.split(separator: "/").count
                        let rightDepth = $1.split(separator: "/").count
                        return leftDepth == rightDepth ? $0 < $1 : leftDepth < rightDepth
                    }
                    var payloadRoots: [String] = []
                    for candidate in orderedRoots
                    where !payloadRoots.contains(
                        where: { candidate.hasPrefix($0 + "/") })
                    {
                        payloadRoots.append(candidate)
                    }

                    for payloadPath in payloadRoots {
                        try Task.checkCancellation()
                        let ext = (payloadPath as NSString).pathExtension.lowercased()
                        let payloadURL = root.appendingPathComponent(payloadPath, isDirectory: true)
                        let descendants = entries.filter {
                            $0.path == payloadPath || $0.path.hasPrefix(payloadPath + "/")
                        }
                        guard !descendants.isEmpty else { continue }
                        for entry in descendants {
                            guard ArchivePathGuard.isSafe(entry.path), !entry.isSymlink else {
                                throw InjectionError.unsafeSymlinkTarget(entry.path)
                            }
                            if entry.path == payloadPath {
                                try FileManager.default.createDirectory(
                                    at: payloadURL, withIntermediateDirectories: true)
                                continue
                            }
                            let relative = String(entry.path.dropFirst(payloadPath.count + 1))
                            guard ArchivePathGuard.isSafe(relative) else {
                                throw InjectionError.unsafeSymlinkTarget(entry.path)
                            }
                            let destination = payloadURL.appendingPathComponent(relative)
                            if entry.isDirectory {
                                try FileManager.default.createDirectory(
                                    at: destination, withIntermediateDirectories: true)
                            } else {
                                try FileManager.default.createDirectory(
                                    at: destination.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
                                try entry.data.write(to: destination, options: .atomic)
                            }
                        }
                        try Self.validateTree(payloadURL)
                        if ext == "appex" {
                            guard let bundle = Bundle(url: payloadURL),
                                bundle.infoDictionary?["CFBundlePackageType"] as? String == "XPC!",
                                let extensionPoint = (bundle.infoDictionary?["NSExtension"] as? [String: Any])?[
                                    "NSExtensionPointIdentifier"] as? String,
                                !extensionPoint.isEmpty,
                                bundle.bundleIdentifier != nil,
                                bundle.executableURL != nil
                            else {
                                throw InjectionError.unsafePayload(
                                    payloadURL.lastPathComponent + " (invalid app extension metadata)")
                            }
                            prepared.append(
                                .init(
                                    url: payloadURL, isFramework: false, isAppExtension: true))
                        } else if ext == "framework" {
                            guard Bundle(url: payloadURL)?.executableURL != nil else {
                                throw InjectionError.unsafePayload(
                                    payloadURL.lastPathComponent + " (framework executable missing)")
                            }
                            prepared.append(.init(url: payloadURL, isFramework: true))
                        } else {
                            guard let bundle = Bundle(url: payloadURL),
                                bundle.infoDictionary?["CFBundlePackageType"] as? String == "BNDL"
                            else {
                                throw InjectionError.unsafePayload(
                                    payloadURL.lastPathComponent + " (invalid resource bundle metadata)")
                            }
                            prepared.append(
                                .init(url: payloadURL, isFramework: false, isResourceBundle: true))
                        }
                    }

                    for entry in entries
                    where !entry.isDirectory
                        && entry.path.hasSuffix(".dylib")
                        && !payloadRoots.contains(where: { entry.path.hasPrefix($0 + "/") })
                    {
                        try Task.checkCancellation()
                        guard ArchivePathGuard.isSafe(entry.path), !entry.isSymlink else {
                            throw InjectionError.unsafeSymlinkTarget(entry.path)
                        }
                        let target = root.appendingPathComponent(entry.path)
                        try FileManager.default.createDirectory(
                            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try entry.data.write(to: target, options: .atomic)
                        prepared.append(.init(url: target, isFramework: false))
                    }
                case "appex":
                    try Self.validateTree(url)
                    guard let bundle = Bundle(url: url),
                        bundle.infoDictionary?["CFBundlePackageType"] as? String == "XPC!",
                        let extensionPoint = (bundle.infoDictionary?["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"]
                            as? String,
                        !extensionPoint.isEmpty,
                        bundle.bundleIdentifier != nil,
                        bundle.executableURL != nil
                    else {
                        throw InjectionError.unsafePayload(
                            url.lastPathComponent + " (invalid app extension metadata)")
                    }
                    prepared.append(.init(url: url, isFramework: false, isAppExtension: true))
                case "bundle":
                    try Self.validateTree(url)
                    guard let bundle = Bundle(url: url),
                        bundle.infoDictionary?["CFBundlePackageType"] as? String == "BNDL"
                    else {
                        throw InjectionError.unsafePayload(
                            url.lastPathComponent + " (invalid resource bundle metadata)")
                    }
                    prepared.append(.init(url: url, isFramework: false, isResourceBundle: true))
                default:
                    throw InjectionError.unsupportedPayload(url.lastPathComponent)
                }
            }
            guard !prepared.isEmpty else { throw InjectionError.noDylibPayload }
            return PayloadBatch(
                payloads: prepared, scratchDirectory: scratch, debPackages: debPackages)
        } catch {
            if let scratch { try? FileManager.default.removeItem(at: scratch) }
            throw error
        }
    }

    private func targetExecutable(in appDirectory: URL) throws -> URL {
        guard let bundle = Bundle(url: appDirectory), let executable = bundle.executableURL else {
            throw InjectionError.notAnAppBundle
        }
        return executable
    }

    private func payloadExecutable(_ payload: PreparedPayload) throws -> URL {
        guard payload.isFramework else { return payload.url }
        guard let bundle = Bundle(url: payload.url), let executable = bundle.executableURL else {
            throw InjectionError.unsafePayload(payload.url.lastPathComponent + " (framework executable missing)")
        }
        return executable
    }

    private func readImage(at url: URL) throws -> MachOImage {
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                (values.fileSize ?? 0) > 0, (values.fileSize ?? 0) <= 512 * 1_024 * 1_024
            else { throw InjectionError.unsafePayload(url.lastPathComponent) }
            return try MachOImage(data: Data(contentsOf: url, options: [.mappedIfSafe]))
        } catch let error as InjectionError {
            throw error
        } catch {
            throw InjectionError.malformedMachO(url.lastPathComponent)
        }
    }

    private func extensionExecutables(in appDirectory: URL, main: URL) throws -> [URL] {
        guard
            let enumerator = FileManager.default.enumerator(
                at: appDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles])
        else { throw InjectionError.notAnAppBundle }
        var results: [URL] = []
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { throw InjectionError.unsafePayload(url.lastPathComponent) }
            guard values.isDirectory == true, url.pathExtension.lowercased() == "appex" else { continue }
            guard let bundle = Bundle(url: url), let executable = bundle.executableURL else {
                throw InjectionError.missingExecutable
            }
            results.append(executable)
            enumerator.skipDescendants()
        }
        return results.sorted { $0.path < $1.path }
    }

    private func executableImages(in appDirectory: URL, main: URL) throws -> [URL] {
        [main] + (try extensionExecutables(in: appDirectory, main: main))
    }

    private func isSystemDependency(_ path: String) -> Bool {
        path.hasPrefix("/System/Library/") || path.hasPrefix("/usr/lib/")
    }

    private static func requireRegularFile(_ url: URL, maximumBytes: Int = 512 * 1_024 * 1_024) throws {
        guard url.isFileURL,
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, size > 0, size <= maximumBytes
        else { throw InjectionError.unsafePayload(url.lastPathComponent) }
    }

    private static func validateTree(
        _ root: URL,
        maximumFileCount: Int = 10_000,
        maximumEntryBytes: Int64 = 536_870_912,
        maximumTotalBytes: Int64 = 1_073_741_824
    ) throws {
        guard root.isFileURL,
            let rootValues = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            rootValues.isDirectory == true, rootValues.isSymbolicLink != true,
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [])
        else { throw InjectionError.unsafePayload(root.lastPathComponent) }
        var count = 0
        var total: Int64 = 0
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            count += 1
            guard count <= maximumFileCount,
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]),
                values.isSymbolicLink != true,
                values.isRegularFile == true || values.isDirectory == true
            else { throw InjectionError.unsafePayload(url.lastPathComponent) }
            if values.isRegularFile == true {
                let entrySize = Int64(values.fileSize ?? -1)
                let (nextTotal, overflow) = total.addingReportingOverflow(entrySize)
                guard !overflow, entrySize >= 0, entrySize <= maximumEntryBytes,
                    nextTotal <= maximumTotalBytes
                else { throw InjectionError.unsafePayload(url.lastPathComponent) }
                total = nextTotal
            }
        }
    }

    // MARK: - Paths

    private func destinationURL(for payload: PreparedPayload, in appDirectory: URL) throws -> URL {
        let fileName = payload.url.lastPathComponent
        if payload.isAppExtension {
            return appDirectory.appendingPathComponent("PlugIns", isDirectory: true)
                .appendingPathComponent(fileName, isDirectory: true)
        }
        let relativeDirectory: String?
        switch options.folder {
        case .root:
            relativeDirectory = nil
        case .frameworks:
            relativeDirectory = "Frameworks"
        case .custom:
            relativeDirectory =
                options.customPathsByPayload?[fileName]
                ?? options.customRelativePath
                ?? "Frameworks/Injected"
        }
        guard let relativeDirectory else {
            return appDirectory.appendingPathComponent(fileName)
        }
        guard Self.isSafeRelativeDirectory(relativeDirectory) else {
            throw InjectionError.unsafePayload("invalid custom injection directory: \(relativeDirectory)")
        }
        let destination = appDirectory.appendingPathComponent(relativeDirectory, isDirectory: true)
            .appendingPathComponent(fileName)
        let rootPath = appDirectory.standardizedFileURL.path
        guard destination.standardizedFileURL.path.hasPrefix(rootPath + "/") else {
            throw InjectionError.unsafePayload("custom injection directory escapes the app bundle")
        }
        return destination
    }

    private static func isSafeRelativeDirectory(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 512,
            !value.hasPrefix("/"), !value.hasSuffix("/"),
            !value.contains("\\"),
            !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return false }
        let components = value.split(separator: "/", omittingEmptySubsequences: false)
        return !components.isEmpty
            && components.allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".." && $0 != "_CodeSignature"
            }
    }

    private func rpathReference(
        for dylib: URL, appDirectory: URL, mainExecutable: URL
    ) -> String? {
        let appRoot = appDirectory.standardizedFileURL
        let executableDirectory = mainExecutable.deletingLastPathComponent().standardizedFileURL
        let targetDirectory = dylib.deletingLastPathComponent().standardizedFileURL
        guard targetDirectory.path.hasPrefix(appRoot.path + "/"),
            let image = try? readImage(at: mainExecutable)
        else { return nil }

        for runPath in image.runPaths {
            let base: URL
            let suffix: String
            if runPath == "@executable_path" || runPath == "@loader_path" {
                base = executableDirectory
                suffix = ""
            } else if runPath.hasPrefix("@executable_path/") {
                base = executableDirectory
                suffix = String(runPath.dropFirst("@executable_path/".count))
            } else if runPath.hasPrefix("@loader_path/") {
                base = executableDirectory
                suffix = String(runPath.dropFirst("@loader_path/".count))
            } else if runPath.hasPrefix("/") {
                base = URL(fileURLWithPath: "/")
                suffix = String(runPath.dropFirst())
            } else {
                continue
            }
            let resolved =
                suffix.isEmpty
                ? base.standardizedFileURL
                : base.appendingPathComponent(suffix).standardizedFileURL
            guard
                resolved.path == targetDirectory.path
                    || targetDirectory.path.hasPrefix(resolved.path + "/")
            else { continue }
            let relative = String(targetDirectory.path.dropFirst(resolved.path.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let tail = relative.isEmpty ? dylib.lastPathComponent : relative + "/" + dylib.lastPathComponent
            return "@rpath/" + tail
        }
        return nil
    }

    private func loadReference(
        for dylib: URL, appDirectory: URL, mainExecutable: URL
    ) throws -> String {
        let appPath = appDirectory.standardizedFileURL.path
        let executableDirectory = mainExecutable.deletingLastPathComponent().standardizedFileURL.path
        let dylibPath = dylib.standardizedFileURL.path
        guard dylibPath.hasPrefix(appPath + "/"),
            executableDirectory == appPath || executableDirectory.hasPrefix(appPath + "/")
        else { throw InjectionError.unsafePayload(dylib.lastPathComponent) }

        let relativeDylib = String(dylibPath.dropFirst(appPath.count + 1))
        if options.loadPath == .rpath {
            guard
                let reference = rpathReference(
                    for: dylib, appDirectory: appDirectory, mainExecutable: mainExecutable)
            else { throw InjectionError.missingRunPath(dylib.lastPathComponent) }
            return reference
        }

        let relativeExecutableDirectory =
            executableDirectory == appPath
            ? ""
            : String(executableDirectory.dropFirst(appPath.count + 1))
        let baseComponents = relativeExecutableDirectory.split(separator: "/")
        let targetComponents = relativeDylib.split(separator: "/")
        var sharedCount = 0
        while sharedCount < baseComponents.count, sharedCount < targetComponents.count,
            baseComponents[sharedCount] == targetComponents[sharedCount]
        {
            sharedCount += 1
        }
        let climbs = Array(repeating: "..", count: baseComponents.count - sharedCount)
        let suffix = targetComponents.dropFirst(sharedCount)
        let components = climbs + suffix.map { String($0) }
        return "@executable_path/" + components.joined(separator: "/")
    }

    private func extensionReference(
        for dylib: URL, appDirectory: URL, extensionExecutable: URL
    ) throws -> String {
        let executableDirectory = extensionExecutable.deletingLastPathComponent().standardizedFileURL
        let appPath = appDirectory.standardizedFileURL.path
        let dylibPath = dylib.standardizedFileURL.path
        guard executableDirectory.path.hasPrefix(appPath + "/"),
            dylibPath.hasPrefix(appPath + "/")
        else { throw InjectionError.unsafePayload(dylib.lastPathComponent) }

        let relativeExecutableDirectory = String(executableDirectory.path.dropFirst(appPath.count + 1))
        let depth = relativeExecutableDirectory.split(separator: "/").count
        let climb = Array(repeating: "..", count: depth).joined(separator: "/")
        let relativeDylib = String(dylibPath.dropFirst(appPath.count + 1))
        return "@executable_path/\(climb)/\(relativeDylib)"
    }

}
