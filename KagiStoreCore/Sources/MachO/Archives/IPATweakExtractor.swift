// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import KagiStoreDomain
import Storage

/// Scans an imported `.ipa` archive or unpacked `.app` bundle and extracts embedded `.dylib`, `.framework`, `.bundle`,
/// and `.appex` tweaks into the user's Tweak Vault.
public struct IPATweakExtractor: Sendable {
    private let inspector: TweakDependencyInspector

    public init(inspector: TweakDependencyInspector = TweakDependencyInspector()) {
        self.inspector = inspector
    }

    private static let appleSystemPrefixes = [
        "libswift",
        "libclang_rt"
    ]

    /// Extracts non-system dylibs and frameworks from an `.ipa` archive into `vaultDirectory` and returns discovered
    /// artifacts.
    public func extractTweaks(
        fromIPA ipaURL: URL,
        intoVaultDirectory vaultDirectory: URL,
        includeBundlesAndExtensions: Bool = false
    ) throws -> [ExtractedTweakArtifact] {
        let fileManager = FileManager.default
        let stagingDir = fileManager.temporaryDirectory.appendingPathComponent("KagiExtract-\(UUID().uuidString)",
                                                                                                   isDirectory: true)
        defer { try? fileManager.removeItem(at: stagingDir) }

        try ZipArchiveService.extractArchive(at: ipaURL, to: stagingDir, fileManager: fileManager)
        let payloadDir = stagingDir.appendingPathComponent("Payload", isDirectory: true)
        guard let appBundleURL = Self.locateAppBundle(in: payloadDir, fileManager: fileManager)
            ?? Self.locateAppBundle(in: stagingDir, fileManager: fileManager) else {
            throw KagiError.invalidInput("No .app bundle was found inside the IPA archive.")
        }

        return try extractTweaks(
            fromAppBundle: appBundleURL,
            intoVaultDirectory: vaultDirectory,
            includeBundlesAndExtensions: includeBundlesAndExtensions
        )
    }

    /// Scans an unpacked `.app` bundle and copies discovered tweak artifacts into `vaultDirectory`.
    public func extractTweaks(
        fromAppBundle appBundleURL: URL,
        intoVaultDirectory vaultDirectory: URL,
        includeBundlesAndExtensions: Bool = false
    ) throws -> [ExtractedTweakArtifact] {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: vaultDirectory, withIntermediateDirectories: true)
        let standardizedApp = appBundleURL.standardizedFileURL

        guard let enumerator = fileManager.enumerator(
            at: standardizedApp,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let context = ExtractionContext(
            appDirectory: standardizedApp,
            vaultDirectory: vaultDirectory,
            includeBundlesAndExtensions: includeBundlesAndExtensions,
            fileManager: fileManager,
            enumerator: enumerator
        )
        var results: [ExtractedTweakArtifact] = []
        for case let candidateURL as URL in enumerator {
            if let artifact = try extractTweak(at: candidateURL, context: context) {
                results.append(artifact)
            }
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private struct ExtractionContext {
        let appDirectory: URL
        let vaultDirectory: URL
        let includeBundlesAndExtensions: Bool
        let fileManager: FileManager
        let enumerator: FileManager.DirectoryEnumerator
    }

    private func extractTweak(
        at candidateURL: URL,
        context: ExtractionContext
    ) throws -> ExtractedTweakArtifact? {
        let candidate = candidateURL.standardizedFileURL
        let values = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isSymbolicLink != true else { return nil }
        let isDirectory = values?.isDirectory == true
        let fileExtension = candidate.pathExtension.lowercased()
        guard let kind = Self.classifyExtension(fileExtension, isDirectory: isDirectory) else {
            return nil
        }
        guard shouldInclude(
            kind,
            includeBundlesAndExtensions: context.includeBundlesAndExtensions,
            enumerator: context.enumerator
        ) else {
            return nil
        }

        let baseName = candidate.deletingPathExtension().lastPathComponent
        if Self.shouldSkipSystemArtifact(named: baseName, fullName: candidate.lastPathComponent) {
            if isDirectory { context.enumerator.skipDescendants() }
            return nil
        }

        let relativePath = String(candidate.path.dropFirst(context.appDirectory.path.count + 1))
        let dependencies = linkedLibraries(for: candidate, kind: kind)
        let destination = Self.uniqueVaultURL(
            in: context.vaultDirectory,
            preferredName: candidate.lastPathComponent,
            fileManager: context.fileManager
        )
        try context.fileManager.copyItem(at: candidate, to: destination)
        let artifact = ExtractedTweakArtifact(
            name: destination.lastPathComponent,
            kind: kind,
            stagedURL: destination,
            relativeBundlePath: relativePath,
            sizeBytes: Self.computeByteSize(of: destination, fileManager: context.fileManager),
            dependencies: dependencies
        )
        if isDirectory { context.enumerator.skipDescendants() }
        return artifact
    }

    private func shouldInclude(
        _ kind: TweakArtifactKind,
        includeBundlesAndExtensions: Bool,
        enumerator: FileManager.DirectoryEnumerator
    ) -> Bool {
        guard (kind == .bundle || kind == .appex) && !includeBundlesAndExtensions else {
            return true
        }
        enumerator.skipDescendants()
        return false
    }

    private func linkedLibraries(for candidate: URL, kind: TweakArtifactKind) -> [String] {
        let binaryURL: URL
        switch kind {
        case .dylib:
            binaryURL = candidate
        case .framework:
            guard let executableURL = Self.frameworkExecutableURL(for: candidate) else { return [] }
            binaryURL = executableURL
        default:
            return []
        }
        return (try? inspector.inspect(binaryURL: binaryURL))?.linkedLibraries ?? []
    }

    // MARK: - Helpers

    private static func locateAppBundle(in directory: URL, fileManager: FileManager) -> URL? {
        guard let items = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return items.first { $0.pathExtension.lowercased() == "app" }
    }

    private static func classifyExtension(_ ext: String, isDirectory: Bool) -> TweakArtifactKind? {
        switch ext {
        case "dylib" where !isDirectory: .dylib
        case "framework" where isDirectory: .framework
        case "bundle" where isDirectory: .bundle
        case "appex" where isDirectory: .appex
        case "deb" where !isDirectory: .deb
        default: nil
        }
    }

    private static func shouldSkipSystemArtifact(named baseName: String, fullName: String) -> Bool {
        let lowerBase = baseName.lowercased()
        let lowerFull = fullName.lowercased()
        if lowerFull == "cydiasubstrate.framework" || lowerBase == "libsubstrate" || lowerBase == "ellekit" {
            return true
        }
        return appleSystemPrefixes.contains { lowerBase.hasPrefix($0) }
    }

    static func frameworkExecutableURL(for frameworkURL: URL) -> URL? {
        let infoURL = frameworkURL.appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: infoURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let execName = plist["CFBundleExecutable"] as? String {
            let candidate = frameworkURL.appendingPathComponent(execName)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let fallbackName = frameworkURL.deletingPathExtension().lastPathComponent
        let fallback = frameworkURL.appendingPathComponent(fallbackName)
        return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
    }

    static func uniqueVaultURL(in directory: URL, preferredName: String, fileManager: FileManager) -> URL {
        let safe = URL(fileURLWithPath: preferredName).lastPathComponent
        let initial = directory.appendingPathComponent(safe)
        guard fileManager.fileExists(atPath: initial.path) else { return initial }
        let stem = initial.deletingPathExtension().lastPathComponent
        let ext = initial.pathExtension
        var index = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    static func computeByteSize(of url: URL, fileManager: FileManager) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory != true {
            return Int64(values?.fileSize ?? 0)
        }
        guard let enumerator = fileManager.enumerator(at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let child as URL in enumerator {
            let childValues = try? child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if childValues?.isDirectory != true {
                total += Int64(childValues?.fileSize ?? 0)
            }
        }
        return total
    }
}
