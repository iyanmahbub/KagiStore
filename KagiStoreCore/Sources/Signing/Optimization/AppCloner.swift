// Copyright (c) KagiStore. All rights reserved.

import Archives
import Foundation
import KagiStoreDomain
import Storage

/// Bundle suffix and PPQ-protection cloner that produces side-by-side installs.
///
/// The cloner reuses ``IPASlimmer`` for bundle-identifier math so a cloned archive gets
/// the same identifiers as an in-place clone signed by `CertificateSigningService`.
public struct AppCloner: Sendable {
    public struct ClonePlan: Sendable, Equatable {
        public var originalBundleIdentifier: String
        public var cloneBundleIdentifier: String
        public var suffix: String
        public var ppqToken: String?
        public var slimmingOptions: IPASlimmingOptions

        public var summary: String {
            ppqToken == nil
                ? "Clone as \(cloneBundleIdentifier)"
                : "Clone as \(cloneBundleIdentifier) with PPQ \(ppqToken ?? "")"
        }

        public init(originalBundleIdentifier: String,
                    cloneBundleIdentifier: String,
                    suffix: String,
                    ppqToken: String? = nil,
                    slimmingOptions: IPASlimmingOptions) {
            self.originalBundleIdentifier = originalBundleIdentifier
            self.cloneBundleIdentifier = cloneBundleIdentifier
            self.suffix = suffix
            self.ppqToken = ppqToken
            self.slimmingOptions = slimmingOptions
        }
    }

    public enum CloneError: LocalizedError, Equatable {
        case invalidArchive
        case emptySuffix
        case clonerCapacityReached(Int)

        public var errorDescription: String? {
            switch self {
            case .invalidArchive: "The archive does not contain a Payload/*.app bundle."
            case .emptySuffix: "Enter a clone suffix such as work, test, or 2."
            case .clonerCapacityReached(let count): "This app already has \(count) clones."
            }
        }
    }

    /// Default cap to keep a single app from flooding the home screen.
    public static let defaultMaximumClones = 12

    private let slimmer: IPASlimmer
    private let fileManager: FileManager

    public init(slimmer: IPASlimmer = IPASlimmer(), fileManager: FileManager = .default) {
        self.slimmer = slimmer
        self.fileManager = fileManager
    }

    /// Sanitizes a user suffix into a bundle-safe token.
    public static func sanitize(suffix: String) -> String {
        suffix
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { result, character in
                if character == "-", result.last == "-" { return }
                result.append(character)
            }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Computes the clone identifiers before any file is touched.
    public func plan(
        originalBundleIdentifier: String,
        suffix: String,
        enablePPQProtection: Bool = false,
        stripWatchApps: Bool = true,
        stripUnusedLocalizations: Bool = true
    ) throws -> ClonePlan {
        let token = Self.sanitize(suffix: suffix)
        guard !token.isEmpty else { throw CloneError.emptySuffix }
        let ppqToken = enablePPQProtection ? IPASlimmer.generatePPQToken() : nil
        let options = IPASlimmingOptions(
            stripWatchApps: stripWatchApps,
            stripUnusedLocalizations: stripUnusedLocalizations,
            retainedLocalizations: ["Base", "en"],
            cloneSuffix: token,
            enablePPQProtection: enablePPQProtection,
            ppqToken: ppqToken
        )
        let resolved = slimmer.resolveBundleIdentifier(originalBundleIdentifier: originalBundleIdentifier,
                                                       options: options)
        return ClonePlan(
            originalBundleIdentifier: originalBundleIdentifier,
            cloneBundleIdentifier: resolved,
            suffix: token,
            ppqToken: ppqToken,
            slimmingOptions: options
        )
    }

    /// Produces a cloned `.ipa` beside `archiveURL` without touching the original.
    public func clone(archiveURL: URL, plan: ClonePlan, outputDirectory: URL) throws -> URL {
        let workspace = fileManager.temporaryDirectory.appendingPathComponent("KagiClone-\(UUID().uuidString)",
                                                                                                isDirectory: true)
        defer { try? fileManager.removeItem(at: workspace) }
        do {
            try ZipArchiveService.extractArchive(at: archiveURL, to: workspace, fileManager: fileManager)
        } catch {
            throw CloneError.invalidArchive
        }
        guard let appBundle = workspace.firstPayloadAppBundle(fileManager: fileManager) else {
            throw CloneError.invalidArchive
        }
        _ = try slimmer.apply(to: appBundle, options: plan.slimmingOptions, fileManager: fileManager)
        try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let fileName = "\(appBundle.deletingPathExtension().lastPathComponent)-\(plan.suffix).ipa"
        let destination = outputDirectory.appendingPathComponent(fileName)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try ZipArchiveService.createArchive(from: workspace, to: destination, fileManager: fileManager)
        return destination
    }

    /// Lists existing clone suffixes derived from library records for one base bundle ID.
    public static func existingSuffixes(
        bundleIdentifier: String,
        clones: [StoredLibraryApp]
    ) -> [String] {
        clones.compactMap { app in
            guard app.bundleIdentifier.hasPrefix(bundleIdentifier + ".clone.") else { return nil }
            return String(app.bundleIdentifier.dropFirst(bundleIdentifier.count + ".clone.".count))
        }
    }

    /// Enforces the per-app clone cap before enqueuing another signing run.
    public func validateCapacity(existingSuffixes: [String], maximum: Int = AppCloner.defaultMaximumClones) throws {
        guard existingSuffixes.count < maximum else {
            throw CloneError.clonerCapacityReached(existingSuffixes.count)
        }
    }
}
