// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import KagiStoreDomain
import Storage

// / Scans an imported `.ipa` archive or unpacked `.app` bundle and extracts embedded `.dylib`, `.framework`, `.bundle`,
// and `.appex` tweaks into the user's Tweak Vault.
public struct IPATweakExtractor: Sendable {
    private let inspector: TweakDependencyInspector

    public init(inspector: TweakDependencyInspector = TweakDependencyInspector()) {
        self.inspector = inspector
    }

    private static let appleSystemPrefixes = [
        "libswift",
        "libclang_rt"
    ]

// / Extracts non-system dylibs and frameworks from an `.ipa` archive into `vaultDirectory` and returns discovered
    // artifacts.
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
        let mainExecutableLinkedSet = Self.mainExecutableLinkedBasenames(in: standardizedApp, inspector: inspector)

        guard let enumerator = fileManager.enumerator(
            at: standardizedApp,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [ExtractedTweakArtifact] = []

        for case let candidateURL as URL in enumerator {
            let standardizedCandidate = candidateURL.standardizedFileURL
            let values = try? standardizedCandidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                continue
            }

            let ext = standardizedCandidate.pathExtension.lowercased()
            guard let kind = Self.classifyExtension(ext, isDirectory: values?.isDirectory == true) else {
                continue
            }

            if (kind == .bundle || kind == .appex) && !includeBundlesAndExtensions {
                enumerator.skipDescendants()
                continue
            }

            let baseName = standardizedCandidate.deletingPathExtension().lastPathComponent
            if Self.shouldSkipSystemArtifact(named: baseName, fullName: standardizedCandidate.lastPathComponent) {
                if values?.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }

            // If scanning frameworks, prioritize injected frameworks or substrate-linked frameworks.
            let relativePath = String(standardizedCandidate.path.dropFirst(standardizedApp.path.count + 1))
            var dependencies: [String] = []
            if kind == .dylib {
                if let report = try? inspector.inspect(binaryURL: standardizedCandidate) {
                    dependencies = report.linkedLibraries
                }
            } else if kind == .framework {
                if let fwExec = Self.frameworkExecutableURL(for: standardizedCandidate) {
                    if let report = try? inspector.inspect(binaryURL: fwExec) {
                        dependencies = report.linkedLibraries
                        let isInjected =
                            mainExecutableLinkedSet.contains(standardizedCandidate.lastPathComponent.lowercased())
                            || mainExecutableLinkedSet.contains(fwExec.lastPathComponent.lowercased())
                        if !isInjected && !report.requiresSubstrateLoader && !mainExecutableLinkedSet.isEmpty {
                            // Still include frameworks inside Frameworks/ when explicitly extracting from modded IPAs
                            // unless they are clearly standard Swift runtime stubs.
                            _ = isInjected
                        }
                    }
                }
            }

            let destination = Self.uniqueVaultURL(
                in: vaultDirectory,
                preferredName: standardizedCandidate.lastPathComponent,
                fileManager: fileManager
            )
            try fileManager.copyItem(at: standardizedCandidate, to: destination)
            let totalSize = Self.computeByteSize(of: destination, fileManager: fileManager)

            results.append(ExtractedTweakArtifact(
                name: destination.lastPathComponent,
                kind: kind,
                stagedURL: destination,
                relativeBundlePath: relativePath,
                sizeBytes: totalSize,
                dependencies: dependencies
            ))

            if values?.isDirectory == true {
                enumerator.skipDescendants()
            }
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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

    private static func mainExecutableLinkedBasenames(in appURL: URL,
                                                      inspector: TweakDependencyInspector) -> Set<String> {
        let infoURL = appURL.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
              let executableName = plist["CFBundleExecutable"] as? String else {
            return []
        }
        let execURL = appURL.appendingPathComponent(executableName)
        guard let report = try? inspector.inspect(binaryURL: execURL) else {
            return []
        }
        var names: Set<String> = []
        for lib in report.linkedLibraries {
            for component in lib.split(separator: "/") {
                names.insert(component.lowercased())
            }
        }
        return names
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
