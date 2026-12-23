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
        /// `@executable_path/` — resolved next to the main binary.
        case executablePath = "@executable_path"
        /// `@rpath/` — resolved through the bundle's runpath list.
        case rpath = "@rpath"
    }

    public enum Folder: String, Sendable, Codable, CaseIterable {
        case root = "/"
        case frameworks = "/Frameworks/"
    }

    /// Prefix written into the new `LC_LOAD_DYLIB`.
    public var loadPath: LoadPath
    /// Bundle subfolder the dylib is copied into.
    public var folder: Folder
    /// Also link the dylib into every app extension executable.
    public var injectIntoExtensions: Bool
    /// Paths (inside the bundle) whose load commands should be stripped.
    public var removeLoadCommands: [String]

    public init(
        loadPath: LoadPath = .executablePath,
        folder: Folder = .frameworks,
        injectIntoExtensions: Bool = false,
        removeLoadCommands: [String] = []
    ) {
        self.loadPath = loadPath
        self.folder = folder
        self.injectIntoExtensions = injectIntoExtensions
        self.removeLoadCommands = removeLoadCommands
    }
}

/// Copies tweak files into an app bundle and links them into its
/// executables before signing.
///
/// Supported payloads are loose dylibs, frameworks, bundles, and Debian
/// packages whose data archive contains them. The re-linking steps run
/// through `MachOImage`, so an image that cannot take the new load
/// command fails the injection loudly instead of producing a package
/// that crashes at launch.
public struct PackageInjector: Sendable {
    public enum InjectionError: Error, Equatable {
        case notAnAppBundle
        case missingExecutable
        case noRoomForLoadCommand(String)
        case unsafeSymlinkTarget(String)
    }

    public var options: InjectionOptions

    public init(options: InjectionOptions = InjectionOptions()) {
        self.options = options
    }

    /// Injects every payload in `payloads` into the app at `appDirectory`
    /// and returns the dylib names that were linked in.
    @discardableResult
    public func inject(payloads: [URL], into appDirectory: URL) throws -> [String] {
        let fileManager = FileManager.default
        guard let bundle = Bundle(url: appDirectory),
            let mainExecutable = bundle.executableURL
        else {
            throw InjectionError.notAnAppBundle
        }

        var staged: [URL] = []
        var scratch: URL?
        defer {
            if let scratch { try? fileManager.removeItem(at: scratch) }
        }

        for payload in payloads {
            switch payload.pathExtension.lowercased() {
            case "dylib":
                staged.append(payload)
            case "framework":
                staged.append(payload)
            case "bundle":
                staged.append(payload)
            case "deb":
                let workspace = fileManager.temporaryDirectory
                    .appendingPathComponent(
                        "KagiStore-inject-\(UUID().uuidString)",
                        isDirectory: true)
                try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
                scratch = workspace
                let entries = try DebArchive.entries(from: payload)
                for entry in entries where !entry.isDirectory {
                    // Tweak payloads ship dylibs; framework containers from a
                    // deb arrive as loose inner files and are skipped.
                    guard entry.path.hasSuffix(".dylib") else { continue }
                    let target = workspace.appendingPathComponent(entry.path)
                    try fileManager.createDirectory(
                        at: target.deletingLastPathComponent(),
                        withIntermediateDirectories: true)
                    if entry.isSymlink {
                        let destination = String(decoding: entry.data, as: UTF8.self)
                        guard
                            !ZipArchiveReader.symlinkTarget(
                                destination,
                                escapes: entry.path)
                        else {
                            throw InjectionError.unsafeSymlinkTarget(entry.path)
                        }
                        try? fileManager.removeItem(at: target)
                        try fileManager.createSymbolicLink(
                            atPath: target.path, withDestinationPath: destination)
                    } else {
                        try entry.data.write(to: target)
                    }
                    staged.append(target)
                }
            default:
                continue
            }
        }

        // Copy payloads into their folders inside the bundle.
        var linkPaths: [String] = []
        var copiedDylibs: [URL] = []
        for url in staged {
            let fileManager = FileManager.default
            switch url.pathExtension.lowercased() {
            case "dylib":
                let destination = destinationURL(
                    for: url.lastPathComponent,
                    in: appDirectory)
                try? fileManager.removeItem(at: destination)
                try fileManager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try fileManager.copyItem(at: url, to: destination)
                copiedDylibs.append(destination)
            case "framework":
                let destination =
                    appDirectory
                    .appendingPathComponent("Frameworks")
                    .appendingPathComponent(url.lastPathComponent)
                if fileManager.fileExists(atPath: destination.path) {
                    try? fileManager.removeItem(at: destination)
                }
                try fileManager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try fileManager.copyItem(at: url, to: destination)
                if let frameworkBundle = Bundle(url: destination),
                    let frameworkExecutable = frameworkBundle.executableURL
                {
                    copiedDylibs.append(frameworkExecutable)
                }
            case "bundle":
                let destination = appDirectory.appendingPathComponent(url.lastPathComponent)
                if fileManager.fileExists(atPath: destination.path) {
                    try? fileManager.removeItem(at: destination)
                }
                try fileManager.copyItem(at: url, to: destination)
            default:
                continue
            }
        }

        // Strip requested load commands first so a failed strip is visible
        // before anything is added.
        if !options.removeLoadCommands.isEmpty {
            let removals = Set(options.removeLoadCommands)
            try rewriteImages(in: appDirectory) { image in
                image.removeLoadDylib(matching: removals)
            }
        }

        // Link each dylib into the main executable.
        for dylib in copiedDylibs {
            let name = dylib.lastPathComponent
            let reference = loadReference(
                for: dylib, appDirectory: appDirectory,
                mainExecutable: mainExecutable)
            do {
                var image = try MachOImage(data: Data(contentsOf: mainExecutable))
                try image.addLoadDylib(reference)
                try image.data.write(to: mainExecutable, options: .atomic)
            } catch {
                throw InjectionError.noRoomForLoadCommand(name)
            }
            linkPaths.append(name)

            // Rewire hard-linked substrate references to the bundled path.
            rewriteInstallNames(in: dylib)
        }

        // Extensions resolve paths relative to their own executable.
        if options.injectIntoExtensions, !copiedDylibs.isEmpty {
            let plugins = appDirectory.appendingPathComponent("PlugIns")
            let extensions = ((try? fileManager.contentsOfDirectory(atPath: plugins.path)) ?? [])
                .filter { $0.hasSuffix(".appex") }
            for extensionName in extensions {
                let extensionBundle = plugins.appendingPathComponent(extensionName)
                guard let extensionExecutable = Bundle(url: extensionBundle)?.executableURL else {
                    continue
                }
                for dylib in copiedDylibs {
                    let reference = extensionReference(
                        for: dylib,
                        appDirectory: appDirectory,
                        extensionExecutable: extensionExecutable)
                    do {
                        var image = try MachOImage(data: Data(contentsOf: extensionExecutable))
                        try image.addLoadDylib(reference)
                        try image.data.write(to: extensionExecutable, options: .atomic)
                    } catch {
                        throw InjectionError.noRoomForLoadCommand(
                            "\(extensionName)/\(dylib.lastPathComponent)")
                    }
                }
            }
        }

        return linkPaths
    }

    // MARK: - Paths

    private func destinationURL(for fileName: String, in appDirectory: URL) -> URL {
        switch options.folder {
        case .root:
            return appDirectory.appendingPathComponent(fileName)
        case .frameworks:
            return appDirectory.appendingPathComponent("Frameworks")
                .appendingPathComponent(fileName)
        }
    }

    /// The load path written for the main executable: frameworks live in
    /// `Frameworks/`, which pairs with `@executable_path/Frameworks/…`,
    /// while root placement pairs with `@executable_path/…`.
    private func loadReference(
        for dylib: URL, appDirectory: URL,
        mainExecutable: URL
    ) -> String {
        let name = dylib.lastPathComponent
        let parent = dylib.deletingLastPathComponent()
        if parent.pathExtension == "framework" {
            let frameworkName = parent.lastPathComponent
            if options.loadPath == .rpath {
                return "@rpath/\(frameworkName)/\(name)"
            }
            return "@executable_path/Frameworks/\(frameworkName)/\(name)"
        }
        let inFrameworks = parent.lastPathComponent == "Frameworks"
        if options.loadPath == .rpath, inFrameworks {
            return "@rpath/\(name)"
        }
        if inFrameworks {
            return "@executable_path/Frameworks/\(name)"
        }
        return "@executable_path/\(name)"
    }

    /// The load path an extension executable needs to reach the same file.
    private func extensionReference(
        for dylib: URL, appDirectory: URL,
        extensionExecutable: URL
    ) -> String {
        let name = dylib.lastPathComponent
        let parent = dylib.deletingLastPathComponent()
        let container = parent.pathExtension == "framework" ? parent.lastPathComponent : nil
        // extension: …/App.app/PlugIns/Ext.appex/Ext
        // dylib:     …/App.app/Frameworks/name
        let executableDir = extensionExecutable.deletingLastPathComponent()
        let commonPrefix = executableDir.path.commonPrefix(with: appDirectory.path)
        if commonPrefix == appDirectory.path {
            let relativeToApp = executableDir.path
                .replacingOccurrences(of: appDirectory.path + "/", with: "")
            let depth = relativeToApp.split(separator: "/").count
            let climb = Array(repeating: "..", count: depth + 1).joined(separator: "/")
            if let container {
                return "@executable_path/\(climb)/Frameworks/\(container)/\(name)"
            }
            if dylib.deletingLastPathComponent().lastPathComponent == "Frameworks" {
                return "@executable_path/\(climb)/Frameworks/\(name)"
            }
            return "@executable_path/\(climb)/\(name)"
        }
        if let container {
            return "@executable_path/../../Frameworks/\(container)/\(name)"
        }
        return "@executable_path/../../Frameworks/\(name)"
    }

    // MARK: - Mach-O edits

    private func rewriteImages(
        in appDirectory: URL,
        _ body: (inout MachOImage) -> Void
    ) throws {
        let fileManager = FileManager.default
        let walker = fileManager.enumerator(
            at: appDirectory,
            includingPropertiesForKeys: nil)
        while let item = walker?.nextObject() as? URL {
            guard item.pathExtension.isEmpty == false else { continue }
            let data = try? Data(contentsOf: item)
            guard let data, MachOImage.looksLikeMachO(data) else { continue }
            var image = try MachOImage(data: data)
            body(&image)
            try image.data.write(to: item, options: .atomic)
        }
    }

    /// Points a dylib's own install names at its new home when the
    /// original referenced the system substrate path.
    private func rewriteInstallNames(in dylib: URL) {
        let substratePaths = [
            "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            "/Library/MobileSubstrate/DynamicLibraries/Library.dylib",
        ]
        guard let data = try? Data(contentsOf: dylib),
            var image = try? MachOImage(data: data)
        else { return }
        var changed = false
        for path in substratePaths {
            if image.dylibLoadPaths.contains(path) {
                let name = dylib.lastPathComponent
                let replacement: String
                if dylib.deletingLastPathComponent().lastPathComponent == "Frameworks",
                    dylib.path.contains(".framework/")
                {
                    replacement = "@rpath/\(dylib.lastPathComponent)/\(executableName(in: dylib))"
                } else {
                    replacement = "@rpath/\(name)"
                }
                changed = image.rewriteInstallName(from: path, to: replacement) || changed
            }
        }
        if changed {
            try? image.data.write(to: dylib, options: .atomic)
        }
    }

    private func executableName(in framework: URL) -> String {
        if let bundle = Bundle(url: framework), let executable = bundle.executableURL {
            return executable.lastPathComponent
        }
        return framework.deletingPathExtension().lastPathComponent
    }
}
