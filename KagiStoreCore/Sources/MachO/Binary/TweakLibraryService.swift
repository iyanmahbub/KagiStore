// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import KagiStoreDomain
import Storage

/// Imports, unpacks, rewrites Mach-O headers, and injects the `ElleKit` Substrate loader
/// for `.deb`, `.dylib`, `.framework`, `.bundle`, and `.appex` tweaks.
public struct TweakLibraryService: TweakInjecting, MachOEngine.Service, Sendable {
    private let inspector: TweakDependencyInspector
    private let substrateFrameworkSourceURL: URL?

    public init(
        inspector: TweakDependencyInspector = TweakDependencyInspector(),
        substrateFrameworkSourceURL: URL? = nil
    ) {
        self.inspector = inspector
        self.substrateFrameworkSourceURL = substrateFrameworkSourceURL
    }

    public func start() async throws {}

    /// Imports an external tweak file (`.deb`, `.dylib`, `.framework`, `.bundle`, `.appex`) into `vaultDirectory`.
    public func importTweak(from sourceURL: URL, intoVaultDirectory vaultDirectory: URL) throws -> TweakItem {
        let fileManager = FileManager.default
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }

        let ext = sourceURL.pathExtension.lowercased()
        guard ["deb", "dylib", "framework", "bundle", "appex"].contains(ext) else {
            throw KagiError.invalidInput(
                "Unsupported tweak format .\(ext). Supported formats: .deb, .dylib, .framework, .bundle, .appex."
            )
        }

        try fileManager.createDirectory(at: vaultDirectory, withIntermediateDirectories: true)
        let destination = IPATweakExtractor.uniqueVaultURL(
            in: vaultDirectory,
            preferredName: sourceURL.lastPathComponent,
            fileManager: fileManager
        )
        try fileManager.copyItem(at: sourceURL, to: destination)

        let displayName: String
        if ext == "deb" {
            let tempDir = fileManager.temporaryDirectory.appendingPathComponent(
                "KagiDebMeta-\(UUID().uuidString)",
                isDirectory: true
            )
            defer { try? fileManager.removeItem(at: tempDir) }
            if let unpacked = try? DebianPackageUnpacker.unpack(
                debURL: destination,
                to: tempDir,
                fileManager: fileManager
            ),
               let name = unpacked.controlFields["name"] ?? unpacked.controlFields["package"],
               !name.isEmpty {
                displayName = name
            } else {
                displayName = destination.deletingPathExtension().lastPathComponent
            }
        } else {
            displayName = destination.deletingPathExtension().lastPathComponent
        }

        return TweakItem(name: displayName, fileURL: destination, isEnabled: true)
    }

    /// Inspects a stored tweak item to report Mach-O dependencies.
    public func inspectDependencies(for tweak: TweakItem) throws -> MachODependencyReport {
        switch tweak.fileURL.pathExtension.lowercased() {
        case "dylib":
            return try inspector.inspect(binaryURL: tweak.fileURL)
        case "framework":
            return try inspectFramework(tweak)
        case "appex":
            return try inspectAppExtension(tweak)
        case "bundle":
            return Self.emptyDependencyReport
        case "deb":
            return try inspectDebianPackage(at: tweak.fileURL)
        default:
            throw KagiError.invalidInput(
                "Unsupported tweak file extension: .\(tweak.fileURL.pathExtension.lowercased())"
            )
        }
    }

    private static let emptyDependencyReport = MachODependencyReport(
        architectures: [],
        linkedLibraries: [],
        rpaths: [],
        requiresSubstrateLoader: false
    )

    private func inspectFramework(_ tweak: TweakItem) throws -> MachODependencyReport {
        guard let executable = IPATweakExtractor.frameworkExecutableURL(for: tweak.fileURL) else {
            throw KagiError.invalidInput("Framework \(tweak.name) does not contain a readable executable.")
        }
        return try inspector.inspect(binaryURL: executable)
    }

    private func inspectAppExtension(_ tweak: TweakItem) throws -> MachODependencyReport {
        guard let executable = Self.bundleExecutableURL(for: tweak.fileURL) else {
            return Self.emptyDependencyReport
        }
        return try inspector.inspect(binaryURL: executable)
    }

    private func inspectDebianPackage(at archiveURL: URL) throws -> MachODependencyReport {
        let fileManager = FileManager.default
        let tempDir = fileManager.temporaryDirectory.appendingPathComponent(
            "KagiDebInspect-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fileManager.removeItem(at: tempDir) }

        let unpacked = try DebianPackageUnpacker.unpack(
            debURL: archiveURL,
            to: tempDir,
            fileManager: fileManager
        )
        let artifacts = Self.collectInjectableArtifacts(in: unpacked.rootDirectory, fileManager: fileManager)
        let reports = artifacts.compactMap { inspectStagedArtifact(at: $0) }
        let usesSubstrate = reports.contains { $0.requiresSubstrateLoader }
            || Self.packageRequiresSubstrate(unpacked.controlFields["depends"])

        return MachODependencyReport(
            architectures: Self.uniqueValues(\.architectures, in: reports),
            linkedLibraries: Self.uniqueValues(\.linkedLibraries, in: reports),
            rpaths: Self.uniqueValues(\.rpaths, in: reports),
            requiresSubstrateLoader: usesSubstrate
        )
    }

    private func inspectStagedArtifact(at artifactURL: URL) -> MachODependencyReport? {
        let executable: URL?
        switch artifactURL.pathExtension.lowercased() {
        case "dylib":
            executable = artifactURL
        case "framework":
            executable = IPATweakExtractor.frameworkExecutableURL(for: artifactURL)
        default:
            return nil
        }
        guard let executable else { return nil }
        return try? inspector.inspect(binaryURL: executable)
    }

    private static func uniqueValues(
        _ keyPath: KeyPath<MachODependencyReport, [String]>,
        in reports: [MachODependencyReport]
    ) -> [String] {
        var values: [String] = []
        for report in reports {
            for value in report[keyPath: keyPath] where !values.contains(value) {
                values.append(value)
            }
        }
        return values
    }

    private static func packageRequiresSubstrate(_ dependencies: String?) -> Bool {
        guard let dependencies = dependencies?.lowercased() else { return false }
        return ["substrate", "ellekit", "libhooker"].contains { dependencies.contains($0) }
    }

    /// Unpacks an IPA, injects enabled tweaks, and repacks the result.
    public func inject(_ tweaks: [TweakItem], into archive: URL) async throws -> URL {
        let enabled = tweaks.filter(\.isEnabled)
        guard !enabled.isEmpty else { return archive }

        let fileManager = FileManager.default
        let workDir = fileManager.temporaryDirectory.appendingPathComponent(
            "KagiTweakIPA-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fileManager.removeItem(at: workDir) }

        let extractDir = workDir.appendingPathComponent("unpacked", isDirectory: true)
        try ZipArchiveService.extractArchive(at: archive, to: extractDir, fileManager: fileManager)

        guard let appBundleURL = extractDir.firstPayloadAppBundle(fileManager: fileManager) else {
            throw KagiError.invalidInput("Archive Payload directory does not contain an .app bundle.")
        }

        _ = try injectIntoAppBundle(enabled, at: appBundleURL)

        let baseName = archive.deletingPathExtension().lastPathComponent
        let suffix = UUID().uuidString.prefix(8)
        let outputName = "\(baseName)-tweaked-\(suffix).ipa"
        let outputURL = fileManager.temporaryDirectory.appendingPathComponent(outputName)
        try ZipArchiveService.createArchive(from: extractDir, to: outputURL, fileManager: fileManager)
        return outputURL
    }

    /// Injects tweaks into an unpacked `.app`, rewriting `LC_LOAD_DYLIB` paths and
    /// provisioning `ElleKit` (`CydiaSubstrate.framework`) when needed.
    @discardableResult
    // MARK: - Internal Helpers

    func rewriteTweakBinaryIfNeeded(at binaryURL: URL, installName: String) throws -> Bool {
        let originalData = try Data(contentsOf: binaryURL)
        let report = try inspector.inspect(machOData: originalData)

        var patched = try TweakDependencyInspector.rewriteDylibPaths(in: originalData) { existing in
            Self.rewriteJailbreakDylibPath(existing)
        }
        if report.installName != nil {
            patched = (try? TweakDependencyInspector.rewriteInstallName(
                in: patched,
                newInstallName: installName
            )) ?? patched
        }
        if patched != originalData {
            try patched.write(to: binaryURL, options: .atomic)
        }

        let updatedReport = (try? inspector.inspect(machOData: patched)) ?? report
        return report.requiresSubstrateLoader || updatedReport.requiresSubstrateLoader
    }

    /// Rewrites jailbreak loader and framework paths to app-bundle `@rpath` entries.
    public static func rewriteJailbreakDylibPath(_ path: String) -> String {
        let lower = path.lowercased()
        if lower.contains("cydiasubstrate") || substrateLoaderSuffixes.contains(where: { lower.hasSuffix($0) }) {
            return substrateLoaderInstallName
        }
        for prefix in frameworkPrefixes where path.hasPrefix(prefix) {
            return "@rpath/" + String(path.dropFirst(prefix.count))
        }
        for prefix in dynamicLibraryPrefixes where path.hasPrefix(prefix) {
            let fileName = URL(fileURLWithPath: path).lastPathComponent
            return "@rpath/\(fileName)"
        }
        return path
    }

    /// Install name the injected executable should link against after rewriting.
    static let substrateLoaderInstallName = "@rpath/CydiaSubstrate.framework/CydiaSubstrate"

    /// Libraries that *are* a Substrate-compatible loader, whatever the jailbreak called them.
    static let substrateLoaderSuffixes = [
        "/libsubstrate.dylib",
        "/libhooker.dylib",
        "/libsubstitute.dylib",
        "/libellekit.dylib"
    ]

    /// Rootful and rootless framework directories, flattened to `@rpath`.
    static let frameworkPrefixes = [
        "/var/jb/Library/Frameworks/",
        "/Library/Frameworks/"
    ]

    /// Tweak library directories across rootful, rootless, and ElleKit layouts.
    static let dynamicLibraryPrefixes = [
        "/var/jb/Library/MobileSubstrate/DynamicLibraries/",
        "/Library/MobileSubstrate/DynamicLibraries/",
        "/var/jb/usr/lib/",
        "/usr/lib/TweakInject/"
    ]

    func ensureElleKitLoader(in frameworksDirectory: URL, fileManager: FileManager) throws {
        let destination = frameworksDirectory.appendingPathComponent("CydiaSubstrate.framework", isDirectory: true)
        if fileManager.fileExists(atPath: destination.appendingPathComponent("CydiaSubstrate").path) {
            return
        }

        // Locate staged ElleKit CydiaSubstrate.framework from explicit configuration, app bundle, or Vendor/ElleKit.
        let candidates: [URL?] = [
            substrateFrameworkSourceURL,
            Bundle.main.url(forResource: "CydiaSubstrate", withExtension: "framework"),
            fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("ElleKit/CydiaSubstrate.framework", isDirectory: true)
        ]

        if let source = candidates.compactMap({ $0 }).first(where: { fileManager.fileExists(atPath: $0.path) }) {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: source, to: destination)
        }
    }

    static func bundleExecutableURL(for bundleURL: URL) -> URL? {
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let execName = plist["CFBundleExecutable"] as? String,
              !execName.isEmpty else {
            return nil
        }
        let execURL = bundleURL.appendingPathComponent(execName)
        return FileManager.default.fileExists(atPath: execURL.path) ? execURL : nil
    }

    static func collectInjectableArtifacts(in debRoot: URL, fileManager: FileManager) -> [URL] {
        let searchRoots = [
            "Library/MobileSubstrate/DynamicLibraries",
            "var/jb/Library/MobileSubstrate/DynamicLibraries",
            "usr/lib/TweakInject",
            "var/jb/usr/lib/TweakInject",
            "Library/Frameworks",
            "var/jb/Library/Frameworks",
            "Library/Application Support",
            "var/jb/Library/Application Support"
        ]

        var collector = InjectableArtifactCollector(fileManager: fileManager)
        for relativePath in searchRoots {
            collector.collect(
                in: debRoot.appendingPathComponent(relativePath, isDirectory: true)
            )
        }
        if collector.artifacts.isEmpty {
            collector.collect(in: debRoot)
        }
        return collector.artifacts
    }

    static func alignAppExtensionBundleIdentifier(at appexURL: URL, hostAppURL: URL) {
        let hostInfoURL = hostAppURL.appendingPathComponent("Info.plist")
        let extInfoURL = appexURL.appendingPathComponent("Info.plist")
        guard let hostPlist = Self.propertyList(at: hostInfoURL),
              let hostBundleID = hostPlist["CFBundleIdentifier"] as? String,
              var extPlist = Self.mutablePropertyList(at: extInfoURL) else {
            return
        }

        let currentExtID = (extPlist["CFBundleIdentifier"] as? String)
            ?? appexURL.deletingPathExtension().lastPathComponent
        guard !currentExtID.hasPrefix(hostBundleID + ".") else { return }
        let fallbackName = appexURL.deletingPathExtension().lastPathComponent
        let suffix = currentExtID.split(separator: ".").last.map(String.init) ?? fallbackName
        extPlist["CFBundleIdentifier"] = "\(hostBundleID).\(suffix)"

        if let serialized = try? PropertyListSerialization.data(fromPropertyList: extPlist, format: .xml, options: 0) {
            try? serialized.write(to: extInfoURL, options: .atomic)
        }
    }

    private static func propertyList(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private static func mutablePropertyList(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(
            from: data,
            options: [.mutableContainersAndLeaves],
            format: nil
        )) as? [String: Any]
    }

}

private struct InjectableArtifactCollector {
    private let fileManager: FileManager
    private var visitedPaths: Set<String> = []
    private(set) var artifacts: [URL] = []

    init(fileManager: FileManager) {
        self.fileManager = fileManager
    }

    mutating func collect(in directory: URL) {
        guard fileManager.fileExists(atPath: directory.path),
              let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
              ) else {
            return
        }

        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            guard ["dylib", "framework", "bundle", "appex"].contains(url.pathExtension.lowercased()) else {
                continue
            }
            if visitedPaths.insert(url.standardizedFileURL.path).inserted {
                artifacts.append(url)
            }
            if values?.isDirectory == true {
                enumerator.skipDescendants()
            }
        }
    }
}
