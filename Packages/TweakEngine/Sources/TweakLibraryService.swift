// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure
import Foundation

/// Manages importing, unpacking, Mach-O rewriting, and `ElleKit` Substrate loader injection for `.deb`, `.dylib`, `.framework`, `.bundle`, and `.appex` tweaks.
public struct TweakLibraryService: TweakInjecting, TweakEngine.Service, Sendable {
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
            throw KagiError.invalidInput("Unsupported tweak format .\(ext). Supported formats: .deb, .dylib, .framework, .bundle, .appex.")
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
            let tempDir = fileManager.temporaryDirectory.appendingPathComponent("KagiDebMeta-\(UUID().uuidString)", isDirectory: true)
            defer { try? fileManager.removeItem(at: tempDir) }
            if let unpacked = try? DebianPackageUnpacker.unpack(debURL: destination, to: tempDir, fileManager: fileManager),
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

    /// Inspects a stored tweak item, unpacking `.deb` or `.framework` payloads when needed, to report Mach-O dependencies.
    public func inspectDependencies(for tweak: TweakItem) throws -> MachODependencyReport {
        let fileManager = FileManager.default
        let ext = tweak.fileURL.pathExtension.lowercased()

        switch ext {
        case "dylib":
            return try inspector.inspect(binaryURL: tweak.fileURL)
        case "framework":
            guard let execURL = IPATweakExtractor.frameworkExecutableURL(for: tweak.fileURL) else {
                throw KagiError.invalidInput("Framework \(tweak.name) does not contain a readable executable.")
            }
            return try inspector.inspect(binaryURL: execURL)
        case "appex":
            guard let execURL = Self.bundleExecutableURL(for: tweak.fileURL) else {
                return MachODependencyReport(architectures: [], linkedLibraries: [], rpaths: [], requiresSubstrateLoader: false)
            }
            return try inspector.inspect(binaryURL: execURL)
        case "bundle":
            return MachODependencyReport(architectures: [], linkedLibraries: [], rpaths: [], requiresSubstrateLoader: false)
        case "deb":
            let tempDir = fileManager.temporaryDirectory.appendingPathComponent("KagiDebInspect-\(UUID().uuidString)", isDirectory: true)
            defer { try? fileManager.removeItem(at: tempDir) }
            let unpacked = try DebianPackageUnpacker.unpack(debURL: tweak.fileURL, to: tempDir, fileManager: fileManager)
            let stagedItems = Self.collectInjectableArtifacts(in: unpacked.rootDirectory, fileManager: fileManager)
            var archs: [String] = []
            var linked: [String] = []
            var rpaths: [String] = []
            var needsSubstrate = false

            for item in stagedItems {
                let targetBinary: URL?
                if item.pathExtension.lowercased() == "dylib" {
                    targetBinary = item
                } else if item.pathExtension.lowercased() == "framework" {
                    targetBinary = IPATweakExtractor.frameworkExecutableURL(for: item)
                } else {
                    targetBinary = nil
                }
                if let targetBinary, let report = try? inspector.inspect(binaryURL: targetBinary) {
                    for arch in report.architectures where !archs.contains(arch) { archs.append(arch) }
                    for lib in report.linkedLibraries where !linked.contains(lib) { linked.append(lib) }
                    for rp in report.rpaths where !rpaths.contains(rp) { rpaths.append(rp) }
                    if report.requiresSubstrateLoader { needsSubstrate = true }
                }
            }
            if let depends = unpacked.controlFields["depends"]?.lowercased(),
               depends.contains("substrate") || depends.contains("ellekit") || depends.contains("libhooker") {
                needsSubstrate = true
            }
            return MachODependencyReport(
                architectures: archs,
                linkedLibraries: linked,
                rpaths: rpaths,
                requiresSubstrateLoader: needsSubstrate
            )
        default:
            throw KagiError.invalidInput("Unsupported tweak file extension: .\(ext)")
        }
    }

    /// Conforms to `TweakInjecting`: unpacks `archive` (`.ipa`), injects enabled tweaks into the `.app` bundle, and repacks a new `.ipa`.
    public func inject(_ tweaks: [TweakItem], into archive: URL) async throws -> URL {
        let enabled = tweaks.filter(\.isEnabled)
        guard !enabled.isEmpty else { return archive }

        let fileManager = FileManager.default
        let workDir = fileManager.temporaryDirectory.appendingPathComponent("KagiTweakIPA-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: workDir) }

        let extractDir = workDir.appendingPathComponent("unpacked", isDirectory: true)
        try ZipArchiveService.extractArchive(at: archive, to: extractDir, fileManager: fileManager)

        let payloadDir = extractDir.appendingPathComponent("Payload", isDirectory: true)
        guard let appBundleURL = (try? fileManager.contentsOfDirectory(at: payloadDir, includingPropertiesForKeys: nil))?.first(where: { $0.pathExtension.lowercased() == "app" }) else {
            throw KagiError.invalidInput("Archive Payload directory does not contain an .app bundle.")
        }

        _ = try inject(enabled, intoAppBundle: appBundleURL)

        let outputURL = fileManager.temporaryDirectory.appendingPathComponent("\(archive.deletingPathExtension().lastPathComponent)-tweaked-\(UUID().uuidString.prefix(8)).ipa")
        try ZipArchiveService.createArchive(from: extractDir, to: outputURL, fileManager: fileManager)
        return outputURL
    }

    /// Injects tweaks directly into an unpacked `.app` bundle, rewriting `LC_LOAD_DYLIB` paths and provisioning `ElleKit` (`CydiaSubstrate.framework`) when needed.
    @discardableResult
    public func inject(_ tweaks: [TweakItem], intoAppBundle appBundleURL: URL) throws -> [String] {
        let enabledTweaks = tweaks.filter(\.isEnabled)
        guard !enabledTweaks.isEmpty else { return [] }

        let fileManager = FileManager.default
        guard let mainExecURL = Self.bundleExecutableURL(for: appBundleURL) else {
            throw KagiError.invalidInput("Application bundle is missing CFBundleExecutable.")
        }

        let frameworksDir = appBundleURL.appendingPathComponent("Frameworks", isDirectory: true)
        try fileManager.createDirectory(at: frameworksDir, withIntermediateDirectories: true)

        // Ensure @executable_path/Frameworks is in main executable's LC_RPATH
        if let mainData = try? Data(contentsOf: mainExecURL),
           let updatedMain = try? TweakDependencyInspector.ensureRpath(in: mainData, rpath: "@executable_path/Frameworks") {
            try updatedMain.write(to: mainExecURL, options: .atomic)
        }

        let tempStage = fileManager.temporaryDirectory.appendingPathComponent("KagiTweakStage-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: tempStage, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tempStage) }

        var stagedArtifacts: [URL] = []
        for tweak in enabledTweaks {
            let ext = tweak.fileURL.pathExtension.lowercased()
            if ext == "deb" {
                let debOut = tempStage.appendingPathComponent(UUID().uuidString, isDirectory: true)
                let unpacked = try DebianPackageUnpacker.unpack(debURL: tweak.fileURL, to: debOut, fileManager: fileManager)
                stagedArtifacts.append(contentsOf: Self.collectInjectableArtifacts(in: unpacked.rootDirectory, fileManager: fileManager))
            } else if fileManager.fileExists(atPath: tweak.fileURL.path) {
                let copyDir = tempStage.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fileManager.createDirectory(at: copyDir, withIntermediateDirectories: true)
                let copyURL = copyDir.appendingPathComponent(tweak.fileURL.lastPathComponent)
                try fileManager.copyItem(at: tweak.fileURL, to: copyURL)
                stagedArtifacts.append(copyURL)
            }
        }

        var requiresSubstrate = false
        var injectedLoadCommands: [String] = []
        var injectedDisplayNames: [String] = []

        for artifact in stagedArtifacts {
            let ext = artifact.pathExtension.lowercased()
            switch ext {
            case "dylib":
                let destination = IPATweakExtractor.uniqueVaultURL(
                    in: frameworksDir,
                    preferredName: artifact.lastPathComponent,
                    fileManager: fileManager
                )
                try fileManager.copyItem(at: artifact, to: destination)
                let needsLoader = try rewriteTweakBinaryIfNeeded(at: destination, installName: "@rpath/\(destination.lastPathComponent)")
                if needsLoader { requiresSubstrate = true }
                injectedLoadCommands.append("@rpath/\(destination.lastPathComponent)")
                injectedDisplayNames.append(destination.lastPathComponent)

            case "framework":
                let destination = frameworksDir.appendingPathComponent(artifact.lastPathComponent, isDirectory: true)
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.copyItem(at: artifact, to: destination)
                if let fwExec = IPATweakExtractor.frameworkExecutableURL(for: destination) {
                    let rel = "@rpath/\(destination.lastPathComponent)/\(fwExec.lastPathComponent)"
                    let needsLoader = try rewriteTweakBinaryIfNeeded(at: fwExec, installName: rel)
                    if needsLoader { requiresSubstrate = true }
                    if destination.lastPathComponent.lowercased() != "cydiasubstrate.framework" {
                        injectedLoadCommands.append(rel)
                    }
                    injectedDisplayNames.append(destination.lastPathComponent)
                }

            case "bundle":
                let destination = appBundleURL.appendingPathComponent(artifact.lastPathComponent, isDirectory: true)
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.copyItem(at: artifact, to: destination)
                injectedDisplayNames.append(destination.lastPathComponent)

            case "appex":
                let pluginsDir = appBundleURL.appendingPathComponent("PlugIns", isDirectory: true)
                try fileManager.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
                let destination = IPATweakExtractor.uniqueVaultURL(
                    in: pluginsDir,
                    preferredName: artifact.lastPathComponent,
                    fileManager: fileManager
                )
                try fileManager.copyItem(at: artifact, to: destination)
                Self.alignAppExtensionBundleIdentifier(at: destination, hostAppURL: appBundleURL)
                injectedDisplayNames.append(destination.lastPathComponent)

            default:
                break
            }
        }

        if requiresSubstrate {
            try ensureElleKitLoader(in: frameworksDir, fileManager: fileManager)
        }

        // Inject load commands into main executable
        var executableData = try Data(contentsOf: mainExecURL)
        if requiresSubstrate {
            let substrateCmd = "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
            if fileManager.fileExists(atPath: frameworksDir.appendingPathComponent("CydiaSubstrate.framework/CydiaSubstrate").path) {
                executableData = try TweakDependencyInspector.injectLoadDylib(into: executableData, installPath: substrateCmd, weak: false)
            }
        }
        for loadCmd in injectedLoadCommands {
            executableData = try TweakDependencyInspector.injectLoadDylib(into: executableData, installPath: loadCmd, weak: false)
        }
        try executableData.write(to: mainExecURL, options: .atomic)

        return injectedDisplayNames
    }

    // MARK: - Internal Helpers

    private func rewriteTweakBinaryIfNeeded(at binaryURL: URL, installName: String) throws -> Bool {
        let originalData = try Data(contentsOf: binaryURL)
        let report = try inspector.inspect(machOData: originalData)

        var patched = try TweakDependencyInspector.rewriteDylibPaths(in: originalData) { existing in
            Self.rewriteJailbreakDylibPath(existing)
        }
        if report.installName != nil {
            patched = (try? TweakDependencyInspector.rewriteInstallName(in: patched, newInstallName: installName)) ?? patched
        }
        if patched != originalData {
            try patched.write(to: binaryURL, options: .atomic)
        }

        let updatedReport = (try? inspector.inspect(machOData: patched)) ?? report
        return report.requiresSubstrateLoader || updatedReport.requiresSubstrateLoader
    }

    /// Rewrites hardcoded rootful/rootless jailbreak paths (`CydiaSubstrate`, `libsubstrate.dylib`, `/var/jb/...`) to `@rpath/...`.
    public static func rewriteJailbreakDylibPath(_ path: String) -> String {
        let lower = path.lowercased()
        if lower.contains("cydiasubstrate") || lower.hasSuffix("/libsubstrate.dylib") || lower.hasSuffix("/libhooker.dylib") || lower.hasSuffix("/libsubstitute.dylib") || lower.hasSuffix("/libellekit.dylib") {
            return "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
        }
        for prefix in ["/var/jb/Library/Frameworks/", "/Library/Frameworks/"] where path.hasPrefix(prefix) {
            return "@rpath/" + String(path.dropFirst(prefix.count))
        }
        for prefix in ["/var/jb/Library/MobileSubstrate/DynamicLibraries/", "/Library/MobileSubstrate/DynamicLibraries/", "/var/jb/usr/lib/", "/usr/lib/TweakInject/"] where path.hasPrefix(prefix) {
            let fileName = URL(fileURLWithPath: path).lastPathComponent
            return "@rpath/\(fileName)"
        }
        return path
    }

    private func ensureElleKitLoader(in frameworksDirectory: URL, fileManager: FileManager) throws {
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

        var collected: [URL] = []
        var visitedPaths: Set<String> = []

        for relative in searchRoots {
            let dir = debRoot.appendingPathComponent(relative, isDirectory: true)
            guard fileManager.fileExists(atPath: dir.path),
                  let enumerator = fileManager.enumerator(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                  ) else {
                continue
            }

            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { continue }
                let ext = url.pathExtension.lowercased()
                if ["dylib", "framework", "bundle", "appex"].contains(ext) {
                    let std = url.standardizedFileURL.path
                    if visitedPaths.insert(std).inserted {
                        collected.append(url)
                    }
                    if values?.isDirectory == true {
                        enumerator.skipDescendants()
                    }
                }
            }
        }

        // Fallback scan if package uses non-standard hierarchy
        if collected.isEmpty,
           let enumerator = fileManager.enumerator(
            at: debRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
           ) {
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { continue }
                let ext = url.pathExtension.lowercased()
                if ["dylib", "framework", "bundle", "appex"].contains(ext) {
                    collected.append(url)
                    if values?.isDirectory == true {
                        enumerator.skipDescendants()
                    }
                }
            }
        }

        return collected
    }

    private static func alignAppExtensionBundleIdentifier(at appexURL: URL, hostAppURL: URL) {
        let hostInfoURL = hostAppURL.appendingPathComponent("Info.plist")
        let extInfoURL = appexURL.appendingPathComponent("Info.plist")
        guard let hostData = try? Data(contentsOf: hostInfoURL),
              let hostPlist = try? PropertyListSerialization.propertyList(from: hostData, format: nil) as? [String: Any],
              let hostBundleID = hostPlist["CFBundleIdentifier"] as? String,
              let extData = try? Data(contentsOf: extInfoURL),
              var extPlist = try? PropertyListSerialization.propertyList(from: extData, options: [.mutableContainersAndLeaves], format: nil) as? [String: Any] else {
            return
        }
        let currentExtID = (extPlist["CFBundleIdentifier"] as? String) ?? appexURL.deletingPathExtension().lastPathComponent
        guard !currentExtID.hasPrefix(hostBundleID + ".") else { return }
        let suffix = currentExtID.split(separator: ".").last.map(String.init) ?? appexURL.deletingPathExtension().lastPathComponent
        extPlist["CFBundleIdentifier"] = "\(hostBundleID).\(suffix)"
        if let serialized = try? PropertyListSerialization.data(fromPropertyList: extPlist, format: .xml, options: 0) {
            try? serialized.write(to: extInfoURL, options: .atomic)
        }
    }
}
