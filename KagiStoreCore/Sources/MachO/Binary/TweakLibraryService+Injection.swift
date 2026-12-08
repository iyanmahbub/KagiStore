// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Storage

// MARK: - Tweak Injection Pipeline

extension TweakLibraryService {
    public func injectIntoAppBundle(_ tweaks: [TweakItem], at appBundleURL: URL) throws -> [String] {
        let enabledTweaks = tweaks.filter(\.isEnabled)
        guard !enabledTweaks.isEmpty else { return [] }

        let fileManager = FileManager.default
        guard let mainExecURL = Self.bundleExecutableURL(for: appBundleURL) else {
            throw KagiError.invalidInput("Application bundle is missing CFBundleExecutable.")
        }

        let frameworksDir = appBundleURL.appendingPathComponent("Frameworks", isDirectory: true)
        try fileManager.createDirectory(at: frameworksDir, withIntermediateDirectories: true)

        let tempStage = fileManager.temporaryDirectory
            .appendingPathComponent("KagiTweakStage-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: tempStage, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tempStage) }

        let stagedArtifacts = try stageArtifacts(
            for: enabledTweaks,
            into: tempStage,
            fileManager: fileManager
        )
        let outcome = try installArtifacts(
            stagedArtifacts,
            appBundleURL: appBundleURL,
            frameworksDir: frameworksDir,
            fileManager: fileManager
        )

        if outcome.requiresSubstrate {
            try ensureElleKitLoader(in: frameworksDir, fileManager: fileManager)
        }
        try patchMainExecutable(
            at: mainExecURL,
            frameworksDir: frameworksDir,
            loadCommands: outcome.loadCommands,
            requiresSubstrate: outcome.requiresSubstrate,
            fileManager: fileManager
        )
        return outcome.displayNames
    }

    @available(*, deprecated, renamed: "injectIntoAppBundle(_:at:)")
    public func inject(_ tweaks: [TweakItem], intoAppBundle appBundleURL: URL) throws -> [String] {
        try injectIntoAppBundle(tweaks, at: appBundleURL)
    }

    /// Expands `.deb` payloads and copies loose artifacts into a scratch directory so later
    /// stages only ever see plain files and bundles.
    func stageArtifacts(
        for tweaks: [TweakItem],
        into tempStage: URL,
        fileManager: FileManager
    ) throws -> [URL] {
        var stagedArtifacts: [URL] = []
        for tweak in tweaks {
            let ext = tweak.fileURL.pathExtension.lowercased()
            if ext == "deb" {
                let debOut = tempStage.appendingPathComponent(UUID().uuidString, isDirectory: true)
                let unpacked = try DebianPackageUnpacker.unpack(
                    debURL: tweak.fileURL,
                    to: debOut,
                    fileManager: fileManager
                )
                stagedArtifacts.append(contentsOf: Self.collectInjectableArtifacts(
                    in: unpacked.rootDirectory,
                    fileManager: fileManager
                ))
            } else if fileManager.fileExists(atPath: tweak.fileURL.path) {
                let copyDir = tempStage.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fileManager.createDirectory(at: copyDir, withIntermediateDirectories: true)
                let copyURL = copyDir.appendingPathComponent(tweak.fileURL.lastPathComponent)
                try fileManager.copyItem(at: tweak.fileURL, to: copyURL)
                stagedArtifacts.append(copyURL)
            }
        }
        return stagedArtifacts
    }

    /// Result of placing every staged artifact inside the app bundle.
    struct InstallOutcome {
        var requiresSubstrate = false
        var loadCommands: [String] = []
        var displayNames: [String] = []
    }

    /// Copies each staged artifact to the location iOS expects for its kind.
    func installArtifacts(
        _ stagedArtifacts: [URL],
        appBundleURL: URL,
        frameworksDir: URL,
        fileManager: FileManager
    ) throws -> InstallOutcome {
        var outcome = InstallOutcome()
        for artifact in stagedArtifacts {
            switch artifact.pathExtension.lowercased() {
            case "dylib":
                try installDylib(artifact, into: frameworksDir, outcome: &outcome, fileManager: fileManager)
            case "framework":
                try installFramework(
                    artifact,
                    appBundleURL: appBundleURL,
                    frameworksDir: frameworksDir,
                    outcome: &outcome,
                    fileManager: fileManager
                )
            case "bundle":
                try installBundle(artifact, in: appBundleURL, outcome: &outcome, fileManager: fileManager)
            case "appex":
                try installAppExtension(artifact, in: appBundleURL, outcome: &outcome, fileManager: fileManager)
            default:
                break
            }
        }
        return outcome
    }

    private func installDylib(
        _ artifact: URL,
        into frameworksDir: URL,
        outcome: inout InstallOutcome,
        fileManager: FileManager
    ) throws {
        let destination = IPATweakExtractor.uniqueVaultURL(
            in: frameworksDir,
            preferredName: artifact.lastPathComponent,
            fileManager: fileManager
        )
        try fileManager.copyItem(at: artifact, to: destination)
        let installName = "@rpath/\(destination.lastPathComponent)"
        if try rewriteTweakBinaryIfNeeded(at: destination, installName: installName) {
            outcome.requiresSubstrate = true
        }
        outcome.loadCommands.append(installName)
        outcome.displayNames.append(destination.lastPathComponent)
    }

    private func installFramework(
        _ artifact: URL,
        appBundleURL: URL,
        frameworksDir: URL,
        outcome: inout InstallOutcome,
        fileManager: FileManager
    ) throws {
        let destination = frameworksDir.appendingPathComponent(
            artifact.lastPathComponent,
            isDirectory: true
        )
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: artifact, to: destination)
        guard let executable = IPATweakExtractor.frameworkExecutableURL(for: destination) else { return }

        let installName = "@rpath/\(destination.lastPathComponent)/\(executable.lastPathComponent)"
        if try rewriteTweakBinaryIfNeeded(at: executable, installName: installName) {
            outcome.requiresSubstrate = true
        }
        if destination.lastPathComponent.lowercased() != "cydiasubstrate.framework" {
            outcome.loadCommands.append(installName)
        }
        outcome.displayNames.append(destination.lastPathComponent)
    }

    private func installBundle(
        _ artifact: URL,
        in appBundleURL: URL,
        outcome: inout InstallOutcome,
        fileManager: FileManager
    ) throws {
        let destination = appBundleURL.appendingPathComponent(
            artifact.lastPathComponent,
            isDirectory: true
        )
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: artifact, to: destination)
        outcome.displayNames.append(destination.lastPathComponent)
    }

    private func installAppExtension(
        _ artifact: URL,
        in appBundleURL: URL,
        outcome: inout InstallOutcome,
        fileManager: FileManager
    ) throws {
        let pluginsDir = appBundleURL.appendingPathComponent("PlugIns", isDirectory: true)
        try fileManager.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        let destination = IPATweakExtractor.uniqueVaultURL(
            in: pluginsDir,
            preferredName: artifact.lastPathComponent,
            fileManager: fileManager
        )
        try fileManager.copyItem(at: artifact, to: destination)
        Self.alignAppExtensionBundleIdentifier(at: destination, hostAppURL: appBundleURL)
        outcome.displayNames.append(destination.lastPathComponent)
    }

    /// Adds the loader and per-tweak `LC_LOAD_DYLIB` entries to the main executable.
    func patchMainExecutable(
        at mainExecURL: URL,
        frameworksDir: URL,
        loadCommands: [String],
        requiresSubstrate: Bool,
        fileManager: FileManager
    ) throws {
        var executableData = try Data(contentsOf: mainExecURL)
        if requiresSubstrate || !loadCommands.isEmpty {
            executableData = try TweakDependencyInspector.ensureRpath(
                in: executableData,
                rpath: "@executable_path/Frameworks"
            )
        }
        if requiresSubstrate {
            let loaderPath = frameworksDir
                .appendingPathComponent("CydiaSubstrate.framework/CydiaSubstrate").path
            if fileManager.fileExists(atPath: loaderPath) {
                executableData = try TweakDependencyInspector.injectLoadDylib(
                    into: executableData,
                    installPath: Self.substrateLoaderInstallName,
                    weak: false
                )
            }
        }
        for loadCmd in loadCommands {
            executableData = try TweakDependencyInspector.injectLoadDylib(
                into: executableData,
                installPath: loadCmd,
                weak: false
            )
        }
        try executableData.write(to: mainExecURL, options: .atomic)
    }
}
