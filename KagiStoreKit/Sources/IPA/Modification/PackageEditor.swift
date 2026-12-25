//
//  PackageEditor.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import CoreGraphics
import ImageIO

/// Pre-signing changes to apply to an app bundle: identity, metadata,
/// and file-level trims. Every option is optional; an empty value set
/// leaves the bundle untouched.
public struct PackageEditOptions: Sendable, Codable, Equatable {
    /// New `CFBundleDisplayName` / `CFBundleName`.
    public var displayName: String?
    /// New `CFBundleShortVersionString`.
    public var version: String?
    /// New `CFBundleVersion`.
    public var buildVersion: String?
    /// New `CFBundleIdentifier` for the main app; nested bundles that borrow
    /// its identifier prefix follow the rename at a dot boundary.
    public var bundleIdentifier: String?
    /// New `MinimumOSVersion`.
    public var minimumOS: String?
    /// Lock the interface style written into Info.plist.
    public var appearance: Appearance
    /// Enable `UIFileSharingEnabled`.
    public var fileSharing: Bool
    /// Enable `LSSupportsOpeningDocumentsInPlace`.
    public var documentsInPlace: Bool
    /// Enable `CADisableMinimumFrameDurationOnPhone` (ProMotion).
    public var proMotion: Bool
    /// Force `UIRequiresFullScreen` on iPad.
    public var iPadFullscreen: Bool
    /// Enable `GCSupportsGameMode` (Game Mode).
    public var gameMode: Bool
    /// Enable `UISupportsDocumentBrowser`.
    public var documentBrowser: Bool
    /// Drop `CFBundleURLTypes` so the app registers no URL schemes.
    public var removeURLSchemes: Bool
    /// Plist-serialized dictionary of arbitrary Info.plist keys written
    /// after every managed edit, so user values win over all of them.
    public var infoPlistOverrides: Data?
    /// Info.plist keys removed after every managed edit; user removals
    /// win over all of them.
    public var infoPlistRemovals: [String]
    /// Remove `embedded.mobileprovision` before signing re-embeds a fresh one.
    public var removeProvisioning: Bool
    /// Drop the app's extension containers (`PlugIns`, `Extensions`)
    /// so the signed package ships without appexes.
    public var removePlugins: Bool
    /// Drop the `Watch` companion app from the package.
    public var removeWatch: Bool
    /// Bundle-relative paths to delete (frameworks, resources, extensions).
    public var removeFiles: [String]
    /// Display-name substitutions applied to `InfoPlist.strings` files.
    public var displayNameOverrides: [String: String]
    /// Replacement PNG for every icon slot the bundle declares.
    public var iconPNG: Data?
    /// Suffix appended to the bundle identifier (collision avoidance).
    public var bundleIdentifierSuffix: String?

    public enum Appearance: String, Sendable, Codable, Equatable, CaseIterable {
        case system
        case light
        case dark
    }

    public init(
        displayName: String? = nil, version: String? = nil,
        buildVersion: String? = nil, bundleIdentifier: String? = nil,
        minimumOS: String? = nil, appearance: Appearance = .system,
        fileSharing: Bool = false, documentsInPlace: Bool = false,
        proMotion: Bool = false, iPadFullscreen: Bool = false,
        gameMode: Bool = false, documentBrowser: Bool = false,
        removeURLSchemes: Bool = false, removeProvisioning: Bool = false,
        removePlugins: Bool = false, removeWatch: Bool = false,
        removeFiles: [String] = [], displayNameOverrides: [String: String] = [:],
        iconPNG: Data? = nil, bundleIdentifierSuffix: String? = nil,
        infoPlistOverrides: Data? = nil,
        infoPlistRemovals: [String] = []
    ) {
        self.displayName = displayName
        self.version = version
        self.buildVersion = buildVersion
        self.bundleIdentifier = bundleIdentifier
        self.minimumOS = minimumOS
        self.appearance = appearance
        self.fileSharing = fileSharing
        self.documentsInPlace = documentsInPlace
        self.proMotion = proMotion
        self.iPadFullscreen = iPadFullscreen
        self.gameMode = gameMode
        self.documentBrowser = documentBrowser
        self.removeURLSchemes = removeURLSchemes
        self.removeProvisioning = removeProvisioning
        self.removePlugins = removePlugins
        self.removeWatch = removeWatch
        self.removeFiles = removeFiles
        self.displayNameOverrides = displayNameOverrides
        self.iconPNG = iconPNG
        self.bundleIdentifierSuffix = bundleIdentifierSuffix
        self.infoPlistOverrides = infoPlistOverrides
        self.infoPlistRemovals = infoPlistRemovals
    }

    /// True when nothing would change.
    public var isEmpty: Bool {
        self == PackageEditOptions()
    }

    /// The identifier the bundle will carry after the edits are applied.
    /// A safe raw Info.plist override wins over the managed fields, exactly
    /// as it does in `PackageEditor.apply`.
    public func resolvedBundleIdentifier(current: String) -> String {
        var identifier = bundleIdentifier ?? current
        if let suffix = bundleIdentifierSuffix, !suffix.isEmpty {
            identifier += suffix
        }
        if let data = infoPlistOverrides {
            guard !data.isEmpty, data.count <= 1_048_576,
                let root = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil),
                let dictionary = root as? [String: Any]
            else { return "" }
            if let value = dictionary["CFBundleIdentifier"] {
                return value as? String ?? ""
            }
        }
        return identifier
    }

    /// The main target followed by retained nested app/appex targets, using
    /// the same rename and removal rules as staged editing. Paths are relative
    /// to the root `.app`; legacy callers without paths conservatively assume
    /// a nested target is a PlugIn when `removePlugins` is set.
    public func signingTargetIdentifiers(
        mainBundleIdentifier: String,
        nestedBundleIdentifiers: [String],
        nestedBundlePaths: [String: String] = [:]
    ) -> [String] {
        let main = resolvedBundleIdentifier(current: mainBundleIdentifier)
        let nested = nestedBundleIdentifiers.compactMap { identifier -> String? in
            if removesNestedBundle(at: nestedBundlePaths[identifier]) { return nil }
            return Self.renamedNestedIdentifier(
                identifier, from: mainBundleIdentifier, to: main)
        }.sorted()
        return [main] + nested
    }

    public func resolvedNestedBundleIdentifier(
        current: String, mainBundleIdentifier: String
    ) -> String {
        Self.renamedNestedIdentifier(
            current, from: mainBundleIdentifier,
            to: resolvedBundleIdentifier(current: mainBundleIdentifier))
    }

    /// Rewrites an exact match or a dot-delimited child; a sibling such as
    /// `com.example.app2` must not be mistaken for `com.example.app`.
    static func renamedNestedIdentifier(
        _ identifier: String, from old: String, to new: String
    ) -> String {
        guard old != new, !old.isEmpty, !new.isEmpty else { return identifier }
        if identifier == old { return new }
        guard identifier.hasPrefix(old + ".") else { return identifier }
        return new + String(identifier.dropFirst(old.count))
    }

    fileprivate func removesNestedBundle(at relativePath: String?) -> Bool {
        guard let relativePath else { return removePlugins }
        guard ArchivePathGuard.isSafe(relativePath) else { return false }
        var removals = removeFiles.filter { ArchivePathGuard.isSafe($0) }
        if removePlugins { removals += ["PlugIns", "Extensions"] }
        if removeWatch { removals.append("Watch") }
        return removals.contains { removal in
            relativePath == removal || relativePath.hasPrefix(removal + "/")
        }
    }
}

/// Applies `PackageEditOptions` to an extracted `.app` directory.
///
/// The editor only touches Info.plist, localized name strings, icon PNGs,
/// and files the caller asked to remove; code signing runs afterwards and
/// re-stamps everything the edits invalidated.
public struct PackageEditor: Sendable {
    public enum EditError: LocalizedError, Equatable {
        case unsafeAppDirectory
        case missingInfoPlist
        case unsafeInfoPlist
        case infoPlistTooLarge
        case malformedInfoPlist
        case invalidBundleIdentifier(String)
        case invalidMetadata(String)
        case malformedOverrides
        case unsupportedOverrideKey(String)
        case invalidOverrideValue(String)
        case unsafeRemovalPath(String)
        case unsafeRemovalTarget(String)
        case iconNotFound
        case iconWriteFailed(String)
        case localizedNameNotApplied
        /// The icon payload is not a decodable PNG; nothing was written.
        case invalidIcon

        public var errorDescription: String? {
            switch self {
            case .unsafeAppDirectory:
                "The app bundle must be a regular, non-symlink staging directory."
            case .missingInfoPlist:
                "The app bundle is missing Info.plist."
            case .unsafeInfoPlist:
                "Info.plist must be a regular, non-symlink file."
            case .infoPlistTooLarge:
                "Info.plist exceeds the supported 8 MiB editing limit."
            case .malformedInfoPlist:
                "Info.plist is malformed or its root is not a dictionary."
            case .invalidBundleIdentifier(let value):
                "The bundle identifier is invalid: \(value)"
            case .invalidMetadata(let field):
                "The requested metadata value is invalid: \(field)"
            case .malformedOverrides:
                "Custom Info.plist overrides must be a valid property-list dictionary under 1 MiB."
            case .unsupportedOverrideKey(let key):
                "Custom Info.plist editing does not support the protected or unknown key \(key)."
            case .invalidOverrideValue(let key):
                "The custom Info.plist value for \(key) has an unsupported type or value."
            case .unsafeRemovalPath(let path):
                "The requested removal path is unsafe: \(path)"
            case .unsafeRemovalTarget(let path):
                "The requested removal path contains a symlink or non-directory component: \(path)"
            case .iconNotFound:
                "No supported app icon file was found to replace in the staged bundle."
            case .iconWriteFailed(let reason):
                "The replacement app icon could not be applied: \(reason)"
            case .localizedNameNotApplied:
                "A localized InfoPlist.strings file could not be safely read or updated."
            case .invalidIcon:
                "The selected replacement image is not a valid PNG."
            }
        }
    }

    private static let maximumInfoPlistBytes = 8 * 1_024 * 1_024
    private static let maximumOverrideBytes = 1 * 1_024 * 1_024
    private static let maximumIconBytes = 15 * 1_024 * 1_024
    private static let maximumLocalizedStringsBytes = 1 * 1_024 * 1_024

    private static let allowedOverrideKeys: Set<String> = [
        "CFBundleIdentifier", "CFBundleDisplayName", "CFBundleName",
        "CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion",
        "UIUserInterfaceStyle", "UIFileSharingEnabled",
        "LSSupportsOpeningDocumentsInPlace", "CADisableMinimumFrameDurationOnPhone",
        "UIRequiresFullScreen", "GCSupportsGameMode", "UISupportsDocumentBrowser",
    ]

    private static let allowedRemovalKeys = allowedOverrideKeys.subtracting(["CFBundleIdentifier"])
        .union(["CFBundleURLTypes"])

    public init() {}

    /// Applies `options` to the app bundle at `appDirectory`.
    /// Returns the bundle identifier the app now declares.
    @discardableResult
    public func apply(
        _ options: PackageEditOptions,
        to appDirectory: URL
    ) throws -> String {
        // Validate the icon and the full edit plan before touching the staged
        // bundle. The caller's original IPA is never the editor's destination.
        if let icon = options.iconPNG, !Self.isDecodablePNG(icon) {
            throw EditError.invalidIcon
        }
        let (appRoot, infoURL, originalPlist, originalIdentifier, plistFormat) =
            try Self.validatedAppBundle(at: appDirectory)
        try Self.validateMetadataOptions(options)
        let overrides = try Self.validatedOverrides(options.infoPlistOverrides)
        try Self.validateRemovalKeys(options.infoPlistRemovals)
        try Self.validateRemovalPaths(
            options.removeFiles,
            under: appRoot,
            protectedRelativePaths: ["Info.plist"])
        try Self.validateBuiltInRemovalTargets(options, under: appRoot)

        let newIdentifier = options.resolvedBundleIdentifier(current: originalIdentifier)
        guard BundleIdentifierPolicy.isValid(newIdentifier) else {
            throw EditError.invalidBundleIdentifier(newIdentifier)
        }
        var plist = originalPlist

        if let name = options.displayName, !name.isEmpty {
            plist["CFBundleDisplayName"] = name
            plist["CFBundleName"] = name
        }
        if let version = options.version, !version.isEmpty {
            plist["CFBundleShortVersionString"] = version
        }
        if let build = options.buildVersion, !build.isEmpty {
            plist["CFBundleVersion"] = build
        }
        if let minimumOS = options.minimumOS, !minimumOS.isEmpty {
            plist["MinimumOSVersion"] = minimumOS
        }
        switch options.appearance {
        case .system:
            plist.removeValue(forKey: "UIUserInterfaceStyle")
        case .light:
            plist["UIUserInterfaceStyle"] = "Light"
        case .dark:
            plist["UIUserInterfaceStyle"] = "Dark"
        }
        if options.fileSharing {
            plist["UIFileSharingEnabled"] = true
        }
        if options.documentsInPlace {
            plist["LSSupportsOpeningDocumentsInPlace"] = true
        }
        if options.proMotion {
            plist["CADisableMinimumFrameDurationOnPhone"] = true
        }
        if options.iPadFullscreen {
            plist["UIRequiresFullScreen"] = true
        }
        if options.gameMode {
            plist["GCSupportsGameMode"] = true
        }
        if options.documentBrowser {
            plist["UISupportsDocumentBrowser"] = true
        }
        if options.removeURLSchemes {
            plist.removeValue(forKey: "CFBundleURLTypes")
        }

        let currentIdentifier = originalIdentifier
        if newIdentifier != currentIdentifier {
            plist["CFBundleIdentifier"] = newIdentifier
            // WatchKit targets that pointed at the old identifier follow
            // the rename, the way the platform signer keeps them in sync.
            for key in ["WKAppBundleIdentifier", "WKCompanionAppBundleIdentifier"] {
                if plist[key] as? String == currentIdentifier {
                    plist[key] = newIdentifier
                }
            }
        }
        // User overrides win only for the supported safe metadata keys.
        for (key, value) in overrides {
            plist[key] = value
        }
        for key in options.infoPlistRemovals {
            plist.removeValue(forKey: key)
        }
        // The device allow-list would block installation on other models and
        // is deliberately protected from custom override restoration.
        plist.removeValue(forKey: "UISupportedDevices")
        guard let finalIdentifier = plist["CFBundleIdentifier"] as? String,
            BundleIdentifierPolicy.isValid(finalIdentifier)
        else {
            throw EditError.invalidBundleIdentifier(
                (plist["CFBundleIdentifier"] as? String) ?? "<missing>")
        }
        if finalIdentifier != newIdentifier {
            for key in ["WKAppBundleIdentifier", "WKCompanionAppBundleIdentifier"] {
                if plist[key] as? String == newIdentifier {
                    plist[key] = finalIdentifier
                }
            }
        }

        let iconTargets = try options.iconPNG.map { _ in
            try Self.iconTargets(in: appRoot, plist: plist)
        } ?? []
        let updated = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: plistFormat, options: 0)
        try updated.write(to: infoURL, options: .atomic)

        // Nested bundles that borrowed the original identifier keep their
        // prefix relationship after a rename, and their WatchKit targets
        // follow their own bundle.
        if finalIdentifier != currentIdentifier {
            try Self.rewriteNestedIdentifiers(
                in: appRoot,
                from: currentIdentifier,
                to: finalIdentifier,
                options: options)
        }

        // FairPlay decryption state never belongs in a resigned package.
        try Self.removeIfPresent(appRoot.appendingPathComponent("SC_Info"))

        if options.removeProvisioning {
            try Self.removeIfPresent(appRoot.appendingPathComponent("embedded.mobileprovision"))
        }

        if options.removePlugins {
            for folder in ["PlugIns", "Extensions"] {
                try Self.removeIfPresent(appRoot.appendingPathComponent(folder))
            }
        }
        if options.removeWatch {
            try Self.removeIfPresent(appRoot.appendingPathComponent("Watch"))
        }

        for relative in options.removeFiles {
            try Self.removeIfPresent(Self.path(relative, under: appRoot))
        }

        if let icon = options.iconPNG {
            try Self.replaceIcons(icon, at: iconTargets)
        }

        if !options.displayNameOverrides.isEmpty {
            try rewriteLocalizedNameStrings(in: appRoot, overrides: options.displayNameOverrides)
        }

        return finalIdentifier
    }

    private static func validatedAppBundle(
        at appDirectory: URL
    ) throws -> (
        root: URL, infoURL: URL, plist: [String: Any], identifier: String,
        format: PropertyListSerialization.PropertyListFormat
    ) {
        guard appDirectory.isFileURL,
            let directoryValues = try? appDirectory.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            directoryValues.isDirectory == true,
            directoryValues.isSymbolicLink != true
        else { throw EditError.unsafeAppDirectory }
        let root = appDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let infoURL = root.appendingPathComponent("Info.plist")
        guard FileManager.default.fileExists(atPath: infoURL.path) else {
            throw EditError.missingInfoPlist
        }
        guard let infoValues = try? infoURL.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            infoValues.isRegularFile == true,
            infoValues.isSymbolicLink != true
        else { throw EditError.unsafeInfoPlist }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: infoURL.path),
            let size = (attributes[.size] as? NSNumber)?.intValue,
            size >= 0, size <= maximumInfoPlistBytes
        else { throw EditError.infoPlistTooLarge }
        let data: Data
        do { data = try Data(contentsOf: infoURL, options: [.mappedIfSafe]) }
        catch { throw EditError.malformedInfoPlist }
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard let plist = try? PropertyListSerialization.propertyList(
            from: data, options: [.mutableContainersAndLeaves], format: &format) as? [String: Any]
        else { throw EditError.malformedInfoPlist }
        guard let identifier = plist["CFBundleIdentifier"] as? String,
            BundleIdentifierPolicy.isValid(identifier)
        else {
            throw EditError.invalidBundleIdentifier(
                (plist["CFBundleIdentifier"] as? String) ?? "<missing>")
        }
        return (root, infoURL, plist, identifier, format)
    }

    private static func validateMetadataOptions(_ options: PackageEditOptions) throws {
        for (field, value) in [
            ("display name", options.displayName),
            ("version", options.version),
            ("build version", options.buildVersion),
        ] {
            if let value, !value.isEmpty, !isSafeMetadataText(value) {
                throw EditError.invalidMetadata(field)
            }
        }
        if let minimumOS = options.minimumOS, !minimumOS.isEmpty,
            !isNumericOSVersion(minimumOS)
        {
            throw EditError.invalidMetadata("minimum iOS version")
        }
        if let identifier = options.bundleIdentifier,
            !BundleIdentifierPolicy.isValid(identifier)
        {
            throw EditError.invalidBundleIdentifier(identifier)
        }
        if let suffix = options.bundleIdentifierSuffix,
            !suffix.isEmpty, !isSafeMetadataText(suffix)
        {
            throw EditError.invalidMetadata("bundle identifier suffix")
        }
        for (key, value) in options.displayNameOverrides {
            guard ["CFBundleDisplayName", "CFBundleName"].contains(key),
                isSafeMetadataText(value)
            else { throw EditError.invalidMetadata("localized display name") }
        }
    }

    private static func validatedOverrides(_ data: Data?) throws -> [String: Any] {
        guard let data else { return [:] }
        guard !data.isEmpty, data.count <= maximumOverrideBytes,
            let root = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil),
            let overrides = root as? [String: Any]
        else { throw EditError.malformedOverrides }
        for (key, value) in overrides {
            guard allowedOverrideKeys.contains(key) else {
                throw EditError.unsupportedOverrideKey(key)
            }
            let valid: Bool
            switch key {
            case "CFBundleIdentifier":
                valid = (value as? String).map(BundleIdentifierPolicy.isValid) ?? false
            case "CFBundleDisplayName", "CFBundleName", "CFBundleShortVersionString",
                "CFBundleVersion":
                valid = (value as? String).map(isSafeMetadataText) ?? false
            case "MinimumOSVersion":
                valid = (value as? String).map(isNumericOSVersion) ?? false
            case "UIUserInterfaceStyle":
                valid = ["Light", "Dark"].contains(value as? String ?? "")
            default:
                valid = value as? Bool != nil
            }
            guard valid else { throw EditError.invalidOverrideValue(key) }
        }
        return overrides
    }

    private static func validateRemovalKeys(_ keys: [String]) throws {
        for key in keys where !allowedRemovalKeys.contains(key) {
            throw EditError.unsupportedOverrideKey(key)
        }
    }

    private static func validateRemovalPaths(
        _ paths: [String], under root: URL,
        protectedRelativePaths: Set<String>
    ) throws {
        for relative in paths {
            let components = relative.split(separator: "/", omittingEmptySubsequences: false)
                .map(String.init)
            guard !relative.isEmpty, relative.utf8.count <= 1_024,
                !relative.hasPrefix("/"), !relative.contains("\\"),
                !relative.contains("\0"),
                components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                !protectedRelativePaths.contains(relative)
            else { throw EditError.unsafeRemovalPath(relative) }
            var current = root
            for (index, component) in components.enumerated() {
                current.appendPathComponent(component)
                guard Self.isContained(current, under: root) else {
                    throw EditError.unsafeRemovalPath(relative)
                }
                guard FileManager.default.fileExists(atPath: current.path) else { break }
                guard let values = try? current.resourceValues(
                    forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
                    values.isSymbolicLink != true,
                    index == components.count - 1 || values.isDirectory == true
                else { throw EditError.unsafeRemovalTarget(relative) }
            }
        }
    }

    private static func validateBuiltInRemovalTargets(
        _ options: PackageEditOptions, under root: URL
    ) throws {
        var paths = ["SC_Info"]
        if options.removeProvisioning { paths.append("embedded.mobileprovision") }
        if options.removePlugins { paths += ["PlugIns", "Extensions"] }
        if options.removeWatch { paths.append("Watch") }
        try validateRemovalPaths(paths, under: root, protectedRelativePaths: [])
    }

    private static func isContained(_ candidate: URL, under root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.path
        let candidatePath = candidate.standardizedFileURL.path
        return candidatePath.hasPrefix(rootPath + "/")
    }

    private static func path(_ relative: String, under root: URL) -> URL {
        relative.split(separator: "/").reduce(root) {
            $0.appendingPathComponent(String($1))
        }
    }

    private static func isSafeMetadataText(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256
            && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    private static func isNumericOSVersion(_ value: String) -> Bool {
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        return !components.isEmpty && components.count <= 3
            && components.allSatisfy { component in
                !component.isEmpty && component.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
            }
    }

    private static func removeIfPresent(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw StoreError.signingFailed(
                "Could not apply requested removal at \(url.path): \(error.localizedDescription)")
        }
    }

    // MARK: - Nested identifiers

    /// Rewrites `CFBundleIdentifier` in every nested code bundle that
    /// borrowed `oldIdentifier` as a prefix, and repoints that bundle's
    /// WatchKit targets, so a renamed main bundle keeps its extensions
    /// aligned.
    private static func rewriteNestedIdentifiers(
        in directory: URL,
        from oldIdentifier: String,
        to newIdentifier: String,
        options: PackageEditOptions
    ) throws {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        else { throw EditError.unsafeAppDirectory }
        let rootPath = directory.standardizedFileURL.path
        for case let url as URL in enumerator {
            guard CodeResourcesBuilder.isCodeBundleDirectory(url.lastPathComponent) else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else { throw EditError.unsafeAppDirectory }
            let relative = String(path.dropFirst(rootPath.count + 1))
            if options.removesNestedBundle(at: relative) { continue }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw EditError.unsafeRemovalTarget(url.lastPathComponent)
            }
            let plistURL = url.appendingPathComponent("Info.plist")
            guard fileManager.fileExists(atPath: plistURL.path) else {
                if url.pathExtension == "app" || url.pathExtension == "appex" {
                    throw EditError.missingInfoPlist
                }
                continue
            }
            let plistValues = try plistURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard plistValues.isRegularFile == true, plistValues.isSymbolicLink != true else {
                throw EditError.unsafeInfoPlist
            }
            var plistFormat = PropertyListSerialization.PropertyListFormat.xml
            guard let data = try? Data(contentsOf: plistURL), data.count <= maximumInfoPlistBytes,
                var plist = (try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: &plistFormat)) as? [String: Any],
                let current = plist["CFBundleIdentifier"] as? String
            else { throw EditError.malformedInfoPlist }
            let renamed = PackageEditOptions.renamedNestedIdentifier(
                current, from: oldIdentifier, to: newIdentifier)
            var changed = renamed != current
            if changed {
                guard BundleIdentifierPolicy.isValid(renamed) else {
                    throw EditError.invalidBundleIdentifier(renamed)
                }
                plist["CFBundleIdentifier"] = renamed
            }
            for key in ["WKAppBundleIdentifier", "WKCompanionAppBundleIdentifier"] {
                guard let reference = plist[key] as? String else { continue }
                let rewritten = PackageEditOptions.renamedNestedIdentifier(
                    reference, from: oldIdentifier, to: newIdentifier)
                if rewritten != reference {
                    plist[key] = rewritten
                    changed = true
                }
            }
            guard changed else { continue }
            let rewritten = try PropertyListSerialization.data(
                fromPropertyList: plist, format: plistFormat, options: 0)
            try rewritten.write(to: plistURL, options: .atomic)
        }
    }

    // MARK: - Icons

    /// True when `data` is a structurally valid, decodable PNG.
    ///
    /// The editor writes icon bytes straight over the bundle's declared
    /// icon files, so anything that is not a real image is refused up
    /// front rather than corrupting the package.
    private static func isDecodablePNG(_ data: Data) -> Bool {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count > signature.count, data.count <= maximumIconBytes,
            [UInt8](data.prefix(signature.count)) == signature
        else {
            return false
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetCount(source) > 0,
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1_024,
                    kCGImageSourceShouldCacheImmediately: false,
                ] as CFDictionary)
        else {
            return false
        }
        return image.width > 0 && image.height > 0
    }

    /// Resolves the supported icon files before the editor writes anything.
    private static func iconTargets(in appDirectory: URL, plist: [String: Any]) throws -> [URL] {
        var names: Set<String> = []
        func collect(from icons: [String: Any]) {
            if let files = icons["CFBundleIconFiles"] as? [String] { names.formUnion(files) }
            if let file = icons["CFBundleIconFiles"] as? String { names.insert(file) }
            if let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] { collect(from: primary) }
        }
        if let icons = plist["CFBundleIcons"] as? [String: Any] { collect(from: icons) }
        if let icons = plist["CFBundleIcons~ipad"] as? [String: Any] { collect(from: icons) }
        if let file = plist["CFBundleIconFile"] as? String { names.insert(file) }
        if names.isEmpty {
            names = ["AppIcon60x60", "AppIcon76x76", "AppIcon83.5x83.5", "AppIcon", "Icon"]
        }
        guard names.allSatisfy({
            !$0.isEmpty && !$0.contains("/") && !$0.contains("\\") && !$0.contains("..")
        }) else { throw EditError.invalidMetadata("icon file path") }

        let candidates = try FileManager.default.contentsOfDirectory(
            at: appDirectory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        let targets = candidates.filter { url in
            guard url.lastPathComponent.lowercased().hasSuffix(".png") else { return false }
            let base = String(url.lastPathComponent.dropLast(4))
            return names.contains { name in
                base == name || base.hasPrefix("\(name)@") || base.hasPrefix("\(name).")
            }
        }
        guard !targets.isEmpty else { throw EditError.iconNotFound }
        for target in targets {
            guard let values = try? target.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                values.isRegularFile == true, values.isSymbolicLink != true,
                isContained(target, under: appDirectory)
            else { throw EditError.unsafeRemovalTarget(target.lastPathComponent) }
        }
        return targets
    }

    private static func replaceIcons(_ png: Data, at targets: [URL]) throws {
        for target in targets {
            do { try png.write(to: target, options: .atomic) }
            catch { throw EditError.iconWriteFailed(error.localizedDescription) }
        }
    }

    // MARK: - Localized names

    /// Applies display-name substitutions to every `InfoPlist.strings`
    /// file in the bundle's language folders.
    private func rewriteLocalizedNameStrings(
        in appDirectory: URL,
        overrides: [String: String]
    ) throws {
        let fileManager = FileManager.default
        let contents: [String]
        do { contents = try fileManager.contentsOfDirectory(atPath: appDirectory.path) }
        catch { throw EditError.localizedNameNotApplied }
        for item in contents where item.hasSuffix(".lproj") {
            let localizationURL = appDirectory.appendingPathComponent(item)
            guard let directoryValues = try? localizationURL.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                directoryValues.isDirectory == true,
                directoryValues.isSymbolicLink != true
            else { throw EditError.localizedNameNotApplied }
            let stringsURL = localizationURL.appendingPathComponent("InfoPlist.strings")
            guard fileManager.fileExists(atPath: stringsURL.path) else { continue }
            guard let values = try? stringsURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                values.isRegularFile == true, values.isSymbolicLink != true,
                Self.isContained(stringsURL, under: appDirectory),
                let attributes = try? fileManager.attributesOfItem(atPath: stringsURL.path),
                let size = (attributes[.size] as? NSNumber)?.intValue,
                size >= 0, size <= Self.maximumLocalizedStringsBytes,
                let raw = try? Data(contentsOf: stringsURL),
                let text = String(data: raw, encoding: .utf8)
                    ?? String(data: raw, encoding: .utf16)
            else { throw EditError.localizedNameNotApplied }

            var updated = text
            for (key, value) in overrides {
                let escapedKey = NSRegularExpression.escapedPattern(for: key)
                let pattern = "\"\(escapedKey)\"\\s*=\\s*\"(?:\\\\.|[^\"\\\\])*\";"
                guard let regex = try? NSRegularExpression(pattern: pattern) else {
                    throw EditError.localizedNameNotApplied
                }
                let range = NSRange(updated.startIndex..., in: updated)
                guard regex.firstMatch(in: updated, range: range) != nil else { continue }
                let quotedValue = Self.openStepQuoted(value)
                let replacement = NSRegularExpression.escapedTemplate(
                    for: "\"\(key)\" = \(quotedValue);"
                )
                updated = regex.stringByReplacingMatches(
                    in: updated, range: range, withTemplate: replacement)
            }
            guard updated != text else { continue }
            let encoding: String.Encoding =
                raw.starts(with: [0xFF, 0xFE]) || raw.starts(with: [0xFE, 0xFF])
                ? .utf16 : .utf8
            do {
                guard let data = updated.data(using: encoding) else {
                    throw EditError.localizedNameNotApplied
                }
                try data.write(to: stringsURL, options: .atomic)
            } catch { throw EditError.localizedNameNotApplied }
        }
        // Localized overrides are optional: many apps have no matching
        // localized key, and Info.plist remains the fallback value.
    }

    private static func openStepQuoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }
}
