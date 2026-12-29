//
//  EmbeddedBinaryPlan.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Every Mach-O in a package, and the order they must be signed in.
///
/// The expensive bug this prevents is the one that only shows up on a device:
/// a framework whose binary is called `XUL` rather than `XUL.dylib`, an app
/// extension whose executable has no extension at all, a helper tool in
/// `Resources/`. iOS refuses to launch a process with an unsealed executable,
/// so "which files are executable code" cannot be decided by file extension —
/// it has to be decided by the Mach-O header. That is what this inventory does,
/// and it reports what it found instead of quietly signing a subset.
///
/// The classification below is a *label for the reader*, never a filter: a
/// binary the classifier cannot place is still a binary, and it is still signed.
public struct EmbeddedBinaryInventory: Sendable, Equatable {
    /// What a discovered Mach-O is, as far as the package layout reveals.
    public enum Kind: String, Sendable, Equatable, CaseIterable {
        /// The main executable of a `.app`.
        case mainExecutable
        /// The main executable of an `.appex`.
        case extensionExecutable
        /// Any Mach-O directly inside a `.framework` — with or without a
        /// `.dylib` extension. This is the case extension-based scanners miss.
        case frameworkBinary
        /// A Mach-O whose name ends in `.dylib`.
        case dylib
        /// A Mach-O inside a bundle that is not an app, appex or framework
        /// (`.bundle`, `.xctest`, `.appclip`) that is not its main executable.
        case bundleBinary
        /// A Mach-O in a package that belongs to no code bundle at all.
        case looseBinary

        /// Whether the binary can carry entitlements and be sealed as a code
        /// bundle's main image.
        public var isBundleMainExecutable: Bool {
            switch self {
            case .mainExecutable, .extensionExecutable: return true
            case .frameworkBinary, .dylib, .bundleBinary, .looseBinary: return false
            }
        }
    }

    /// One Mach-O file.
    public struct Binary: Sendable, Equatable, Identifiable, Hashable {
        /// Path inside the package, POSIX separators, no leading slash.
        public let path: String
        public let kind: Kind
        /// True when the file is a FAT container with more than one slice.
        public let isUniversal: Bool

        public var id: String { path }

        /// How deeply nested the file is, for signing order.
        public var depth: Int {
            path.split(separator: "/").count
        }

        public var name: String {
            (path as NSString).lastPathComponent
        }

        public init(path: String, kind: Kind, isUniversal: Bool) {
            self.path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            self.kind = kind
            self.isUniversal = isUniversal
        }
    }

    /// A file that looked like it might be code and is not, kept so the reason
    /// is visible rather than implied.
    public enum Skip: String, Sendable, Equatable, CaseIterable {
        /// The file's first bytes are not a Mach-O or FAT magic.
        case notMachO
        /// A universal binary whose magic is byte-swapped or 64-bit FAT, which
        /// this build refuses to rewrite rather than corrupt.
        case unsupportedUniversalByteOrder
        /// A symbolic link to an image that is already in the plan.
        case duplicateSymlink
        /// A Mach-O that could not be read at all.
        case unreadable
    }

    /// A file that was not added to the plan.
    public struct Skipped: Sendable, Equatable, Hashable {
        public let path: String
        public let reason: Skip

        public init(path: String, reason: Skip) {
            self.path = path
            self.reason = reason
        }
    }

    public let binaries: [Binary]
    public let skipped: [Skipped]

    public init(binaries: [Binary], skipped: [Skipped] = []) {
        self.binaries = binaries
        self.skipped = skipped
    }

    /// Deepest first, then by path: nested code is signed before the bundle
    /// that hashes it. The order is total, so two runs agree.
    public var signingOrder: [Binary] {
        binaries.sorted { lhs, rhs in
            if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
            return lhs.path < rhs.path
        }
    }

    /// The binaries of one kind, in signing order.
    public func binaries(of kind: Kind) -> [Binary] {
        signingOrder.filter { $0.kind == kind }
    }

    public var isEmpty: Bool { binaries.isEmpty }

    /// True only when the path is in the plan.
    public func contains(path: String) -> Bool {
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return binaries.contains { $0.path == normalized }
    }

    /// Why a Mach-O that was discovered is not in the plan. Always empty for an
    /// inventory built by `scan`, which is the point: nothing is dropped
    /// silently.
    public var unplanned: [Skipped] {
        skipped.filter { $0.reason != .notMachO && $0.reason != .duplicateSymlink }
    }

    /// Compares the plan with what a signer reported, so a signer that signed
    /// fewer images than the package contains is caught here.
    public func coverage(signedPaths: [String]) -> Coverage {
        let signed = Set(
            signedPaths.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) })
        let planned = Set(binaries.map(\.path))
        return Coverage(
            planned: planned.count,
            signed: signed.intersection(planned).count,
            missing: planned.subtracting(signed).sorted(),
            unplanned: signed.subtracting(planned).sorted())
    }

    /// The result of comparing a plan with a run.
    public struct Coverage: Sendable, Equatable {
        public let planned: Int
        public let signed: Int
        /// Planned images the run did not sign.
        public let missing: [String]
        /// Images the run signed that the plan never named.
        public let unplanned: [String]

        public var isComplete: Bool {
            missing.isEmpty && unplanned.isEmpty
        }

        public var summary: String {
            if isComplete {
                return "Signed all \(planned) embedded binaries."
            }
            var parts: [String] = []
            if !missing.isEmpty {
                parts.append("\(missing.count) embedded binaries were not signed")
            }
            if !unplanned.isEmpty {
                parts.append("\(unplanned.count) files were signed without being planned")
            }
            return parts.joined(separator: "; ") + "."
        }
    }

    // MARK: - Discovery

    /// Walks `root` and builds the inventory from file headers.
    ///
    /// Symbolic links are followed only when the target resolves inside `root`;
    /// a link to an image already in the plan is recorded as a duplicate rather
    /// than signed twice.
    public static func scan(root: URL) throws -> EmbeddedBinaryInventory {
        let manager = FileManager.default
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard
            let enumerator = manager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        else {
            throw InventoryError.unreadable(rootPath)
        }
        var binaries: [Binary] = []
        var skipped: [Skipped] = []
        var plannedTargets = Set<String>()
        for case let url as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(
                    forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            } catch {
                throw InventoryError.unreadable(url.lastPathComponent)
            }
            if values.isDirectory == true { continue }
            let resolved: URL
            let isLink = values.isSymbolicLink == true
            if isLink {
                resolved = url.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path.hasPrefix(rootPath + "/") else {
                    throw InventoryError.unsafeSymlink(relativePath(url, root: root))
                }
            } else {
                resolved = url
            }
            guard values.isRegularFile == true || isLink else { continue }
            let relative = relativePath(url, root: root)
            let head = leadingBytes(of: resolved, count: 8)
            guard !head.isEmpty else {
                skipped.append(Skipped(path: relative, reason: .unreadable))
                continue
            }
            switch classify(head: head) {
            case .notMachO:
                skipped.append(Skipped(path: relative, reason: .notMachO))
                continue
            case .unreadable:
                // The file existed when it was listed and could not be read now:
                // skipped, never signed as if it were empty.
                skipped.append(Skipped(path: relative, reason: .unreadable))
                continue
            case .unsupported:
                skipped.append(Skipped(path: relative, reason: .unsupportedUniversalByteOrder))
                continue
            case .machO(let universal):
                let target = resolved.standardizedFileURL.path
                if isLink, plannedTargets.contains(target) {
                    skipped.append(Skipped(path: relative, reason: .duplicateSymlink))
                    continue
                }
                plannedTargets.insert(target)
                binaries.append(
                    Binary(
                        path: relative, kind: kind(forRelativePath: relative),
                        isUniversal: universal))
            }
        }
        return EmbeddedBinaryInventory(
            binaries: binaries.sorted { $0.path < $1.path }, skipped: skipped)
    }

    /// What the first bytes of a file say about it.
    public enum HeaderVerdict: Sendable, Equatable {
        case machO(universal: Bool)
        /// A FAT container this build will not rewrite (byte-swapped or 64-bit).
        case unsupported
        case notMachO
        case unreadable
    }

    /// Classifies a file from its leading bytes only. Fat magic is checked
    /// first: `looksLikeMachO` accepts a FAT header too, and the two answers
    /// differ in what may be rewritten.
    public static func classify(head: Data) -> HeaderVerdict {
        guard !head.isEmpty else { return .notMachO }
        if MachOFatImage.isFatContainer(head) {
            // The swapped magic (0xCAFEBABE) is refused: rewriting it would
            // require reversing every field of every slice.
            if Array(head.prefix(4)) == [0xCA, 0xFE, 0xBA, 0xBE] { return .unsupported }
            return .machO(universal: true)
        }
        if MachOImage.looksLikeMachO(head) { return .machO(universal: false) }
        return .notMachO
    }

    /// Labels a Mach-O from its position in the package. Unknown shapes are
    /// `looseBinary`, not errors: a binary that the layout cannot explain is
    /// still signed.
    public static func kind(forRelativePath path: String) -> Kind {
        let components = path.split(separator: "/").map(String.init)
        guard let name = components.last else { return .looseBinary }
        let directories = components.dropLast()
        // A binary sitting directly in a `Frameworks` directory is a framework
        // binary even when it is a bare Mach-O with no `.dylib` extension and no
        // `.framework` wrapper — the case extension-based scanners miss.
        if directories.last?.lowercased() == "frameworks" {
            return .frameworkBinary
        }
        let bundle = directories.last(where: {
            let ext = ($0 as NSString).pathExtension.lowercased()
            return ["app", "appex", "appclip", "bundle", "framework", "xctest"].contains(ext)
        })
        guard let bundle else {
            return name.lowercased().hasSuffix(".dylib") ? .dylib : .looseBinary
        }
        let bundleExtension = (bundle as NSString).pathExtension.lowercased()
        let bundleStem = (bundle as NSString).deletingPathExtension
        let stem = (name as NSString).deletingPathExtension
        switch bundleExtension {
        case "framework":
            return .frameworkBinary
        case "app", "appclip":
            // The main executable is the file named after the bundle and it
            // sits directly in the bundle. Everything else inside is a helper.
            return stem == bundleStem && directories.last == bundle
                ? .mainExecutable : helperKind(for: name)
        case "appex":
            return stem == bundleStem && directories.last == bundle
                ? .extensionExecutable : helperKind(for: name)
        case "bundle", "xctest":
            return .bundleBinary
        default:
            return .looseBinary
        }
    }

    private static func helperKind(for name: String) -> Kind {
        name.lowercased().hasSuffix(".dylib") ? .dylib : .bundleBinary
    }

    /// Why discovery could not finish. Both cases stop signing: a package with a
    /// symlink out of the workspace, or a file that cannot be read, is not
    /// something to sign around.
    public enum InventoryError: Error, LocalizedError, Equatable {
        case unreadable(String)
        case unsafeSymlink(String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let path):
                return "A package member could not be read while listing its binaries: \(path)"
            case .unsafeSymlink(let path):
                return "A package symbolic link points outside the signing workspace: \(path)"
            }
        }
    }

    static func relativePath(_ url: URL, root: URL) -> String {
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        let full = url.standardizedFileURL.path
        if full.hasPrefix(rootPath + "/") {
            return String(full.dropFirst(rootPath.count + 1))
        }
        return url.lastPathComponent
    }

    static func leadingBytes(of url: URL, count: Int) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: count)) ?? Data()
    }
}

extension EmbeddedBinaryInventory.Kind {
    /// Convenience for the paths a package scanner sees most often.
    var isFrameworkOrDylib: Bool {
        self == .frameworkBinary || self == .dylib
    }
}
