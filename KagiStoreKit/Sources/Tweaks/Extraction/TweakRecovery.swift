//
//  TweakRecovery.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// An injectable payload found inside a package.
///
/// Recovering tweaks is the reverse of injecting them: a package that was signed
/// with a `.dylib`, a framework, a resource bundle or an `.appex` already carries
/// them, and re-signing that package without them silently drops features the app
/// depends on. This type names what was found so the caller can put it back.
public struct RecoverableTweak: Identifiable, Sendable, Equatable, Hashable {
    /// The payload's path relative to the extracted package root.
    public let id: String
    public let name: String
    public let kind: TweakPackage.Kind
    public let relativePath: String
    public let byteCount: Int
    /// The directory inside the `.app` the payload sits in, `""` for the root.
    public let folder: String

    public init(
        name: String, kind: TweakPackage.Kind, relativePath: String, byteCount: Int, folder: String
    ) {
        self.id = relativePath
        self.name = name
        self.kind = kind
        self.relativePath = relativePath
        self.byteCount = byteCount
        self.folder = folder
    }

    public var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }

    /// Whether this payload can be added to the install-time injection list.
    ///
    /// Resource bundles are copied as package resources. An app extension may be
    /// recovered only when its bundle identifier belongs to the selected host app;
    /// the vault and signing preflight enforce that relationship and its own profile.
    public var isInjectable: Bool {
        switch kind {
        case .dylib, .deb, .framework, .bundle, .appex: true
        }
    }
}

/// Why a package could not be scanned.
public enum TweakRecoveryError: LocalizedError, Equatable {
    case noAppBundle
    case unsafePath(String)
    case payloadTooLarge(String, Int)
    case tooManyPayloads(Int)
    case copyFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noAppBundle: "The package does not contain a Payload/*.app bundle."
        case .unsafePath(let path): "The package lists an unsafe path: \(path)"
        case .payloadTooLarge(let name, let limit):
            "\(name) is larger than the \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)) recovery limit."
        case .tooManyPayloads(let limit):
            "The package holds more than \(limit) injectable payloads."
        case .copyFailed(let reason): "The payload could not be copied: \(reason)"
        }
    }
}

/// Finds the injectable payloads already inside a package, and copies the ones
/// the user chooses back out into an injection workspace.
///
/// The scan is deliberately shallow in what it trusts: symlinks are skipped, every
/// path must pass the archive path guard, a payload larger than the cap is refused
/// rather than copied, and only the five kinds this build can inject are listed.
public enum TweakRecovery {
    /// The most payloads one scan will report.
    public static let maximumPayloads = 200
    /// The largest single payload that may be recovered.
    public static let maximumPayloadBytes = 64 * 1_024 * 1_024

    /// A completed scan, with the extraction it was taken from.
    public struct Scan: Sendable, Equatable {
        /// The extracted package root; the caller owns deleting it.
        public let packageRoot: URL
        /// The `.app` directory inside the package.
        public let appDirectory: URL
        public let candidates: [RecoverableTweak]
    }

    /// Extracts `packageURL` into a fresh workspace and lists its payloads.
    ///
    /// The caller must remove `Scan.packageRoot` when done with it; it lives under
    /// `workspaceRoot` so it is inside the app's own storage rather than `/tmp`.
    public static func scan(
        packageURL: URL,
        workspaceRoot: URL,
        control: ArchiveExtractionControl? = nil
    ) throws -> Scan {
        let extracted = try IPAPackageWorkspace.extract(
            from: packageURL, into: workspaceRoot, control: control)
        guard let appDirectory = appBundleDirectory(in: extracted) else {
            try? FileManager.default.removeItem(at: extracted)
            throw TweakRecoveryError.noAppBundle
        }
        let candidates = try payloads(inPackageRoot: extracted, appDirectory: appDirectory)
        return Scan(packageRoot: extracted, appDirectory: appDirectory, candidates: candidates)
    }

    /// The `.app` directory of an extracted package.
    public static func appBundleDirectory(in packageRoot: URL) -> URL? {
        let payload = packageRoot.appendingPathComponent("Payload", isDirectory: true)
        let roots = [payload, packageRoot]
        for root in roots {
            guard
                let children = try? FileManager.default.contentsOfDirectory(
                    at: root, includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles])
            else { continue }
            if let app = children.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return app
            }
        }
        return nil
    }

    /// Every injectable payload inside an extracted package, in a stable order.
    ///
    /// Files inside `Frameworks`, `PlugIns`, `Extensions` and the app root are all
    /// found because the walk visits the whole tree; what it reports is decided by
    /// extension and size, not by directory name, so an unusual layout still works.
    public static func payloads(inPackageRoot packageRoot: URL, appDirectory: URL) throws
        -> [RecoverableTweak]
    {
        var found: [RecoverableTweak] = []
        try walk(appDirectory, appDirectory: appDirectory, root: packageRoot, into: &found)
        return found.sorted { left, right in
            left.kind.rawValue == right.kind.rawValue
                ? left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
                : left.kind.rawValue < right.kind.rawValue
        }
    }

    private static func walk(
        _ directory: URL, appDirectory: URL, root: URL, into found: inout [RecoverableTweak]
    ) throws {
        let manager = FileManager.default
        guard
            let children = try? manager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey],
                options: [])
        else { return }
        for url in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try? url.resourceValues(
                forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey])
            // A symlink can point anywhere; a package that uses one to reach
            // outside itself is not something a recovery scan should follow.
            if values?.isSymbolicLink == true { continue }
            let isDirectory = values?.isDirectory ?? url.hasDirectoryPath
            guard let relative = relativePath(of: url, under: root) else { continue }
            guard ArchivePathGuard.isSafe(relative) else {
                throw TweakRecoveryError.unsafePath(relative)
            }
            guard let kind = TweakPackage.Kind.inferred(fromFileName: url.lastPathComponent) else {
                if isDirectory { try walk(url, appDirectory: appDirectory, root: root, into: &found) }
                continue
            }
            if kind == .appex {
                let hostIdentifier = Bundle(url: appDirectory)?.bundleIdentifier
                let extensionInfo = Bundle(url: url)?.infoDictionary
                guard extensionInfo?["CFBundlePackageType"] as? String == "XPC!",
                    let hostIdentifier,
                    let extensionIdentifier = Bundle(url: url)?.bundleIdentifier,
                    extensionIdentifier.hasPrefix(hostIdentifier + "."),
                    extensionIdentifier != hostIdentifier,
                    let extensionPoint = (extensionInfo?["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String,
                    !extensionPoint.isEmpty,
                    Bundle(url: url)?.executableURL != nil
                else {
                    // Keep malformed or foreign-host extensions out of the
                    // selectable recovery list; the signing layer repeats checks.
                    continue
                }
            }
            let size = values?.fileSize ?? 0
            // A directory payload (framework/bundle/appex) has no file size of its
            // own; its budget is checked against the tree it contains.
            let byteCount = isDirectory ? directorySize(url) : size
            guard byteCount <= maximumPayloadBytes else {
                throw TweakRecoveryError.payloadTooLarge(url.lastPathComponent, maximumPayloadBytes)
            }
            guard found.count < maximumPayloads else {
                throw TweakRecoveryError.tooManyPayloads(maximumPayloads)
            }
            let parent =
                relative.contains("/")
                ? String(relative.dropLast(relative.split(separator: "/").last!.count + 1))
                : ""
            found.append(
                RecoverableTweak(
                    name: url.lastPathComponent,
                    kind: kind,
                    relativePath: relative,
                    byteCount: byteCount,
                    folder: parent))
            // A framework or bundle is taken whole: descending into it would report
            // its own dylib as a second, separately injectable payload.
            if isDirectory { continue }
        }
    }

    /// Copies one payload into `directory`, returning where it landed.
    ///
    /// A directory payload is copied as a tree; a file is copied as a file. The
    /// destination never overwrites: a collision adds a numeric suffix, because two
    /// versions of one tweak are a normal thing to keep side by side.
    public static func copy(
        _ candidate: RecoverableTweak, fromAppDirectory appDirectory: URL, into directory: URL
    ) throws -> URL {
        let manager = FileManager.default
        let source = appDirectory.appendingPathComponent(candidate.relativePath)
        guard manager.fileExists(atPath: source.path) else {
            throw TweakRecoveryError.copyFailed("\(candidate.name) is no longer in the package.")
        }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = uniqueDestination(for: candidate.name, in: directory)
        do {
            try manager.copyItem(at: source, to: destination)
        } catch {
            throw TweakRecoveryError.copyFailed(error.localizedDescription)
        }
        return destination
    }

    private static func uniqueDestination(for name: String, in directory: URL) -> URL {
        let manager = FileManager.default
        var candidate = directory.appendingPathComponent(name)
        var counter = 2
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        while manager.fileExists(atPath: candidate.path) {
            let numbered = ext.isEmpty ? "\(base)-\(counter)" : "\(base)-\(counter).\(ext)"
            candidate = directory.appendingPathComponent(numbered)
            counter += 1
        }
        return candidate
    }

    private static func relativePath(of url: URL, under root: URL) -> String? {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath + "/") else { return nil }
        return String(path.dropFirst(rootPath.count + 1))
    }

    private static func directorySize(_ url: URL) -> Int {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard
            let enumerator = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles])
        else { return 0 }
        var total = 0
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(forKeys: keys)
            total += values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0
        }
        return total
    }
}
