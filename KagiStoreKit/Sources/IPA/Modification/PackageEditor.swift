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
    /// New `CFBundleIdentifier` for the main app; extensions keep theirs.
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

    public init(displayName: String? = nil, version: String? = nil,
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
                infoPlistRemovals: [String] = []) {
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
    public func resolvedBundleIdentifier(current: String) -> String {
        var identifier = bundleIdentifier ?? current
        if let suffix = bundleIdentifierSuffix, !suffix.isEmpty {
            identifier += suffix
        }
        return identifier
    }
}

/// Applies `PackageEditOptions` to an extracted `.app` directory.
///
/// The editor only touches Info.plist, localized name strings, icon PNGs,
/// and files the caller asked to remove; code signing runs afterwards and
/// re-stamps everything the edits invalidated.
public struct PackageEditor: Sendable {
    public enum EditError: Error, Equatable {
        case missingInfoPlist
        case malformedInfoPlist
        /// The icon payload is not a decodable PNG; nothing was written.
        case invalidIcon
    }

    public init() {}

    /// Applies `options` to the app bundle at `appDirectory`.
    /// Returns the bundle identifier the app now declares.
    @discardableResult
    public func apply(_ options: PackageEditOptions,
                      to appDirectory: URL) throws -> String {
        // Validate the icon before anything is read or written: a
        // refused payload must leave the bundle exactly as it was.
        if let icon = options.iconPNG, !Self.isDecodablePNG(icon) {
            throw EditError.invalidIcon
        }
        let fileManager = FileManager.default
        let infoURL = appDirectory.appendingPathComponent("Info.plist")
        guard fileManager.fileExists(atPath: infoURL.path) else {
            throw EditError.missingInfoPlist
        }
        let data = try Data(contentsOf: infoURL)
        guard var plist = try PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil) as? [String: Any] else {
            throw EditError.malformedInfoPlist
        }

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

        let currentIdentifier = (plist["CFBundleIdentifier"] as? String) ?? ""
        let newIdentifier = options.resolvedBundleIdentifier(current: currentIdentifier)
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
        // A device allow-list would block installation on every other
        // device; the platform signer always drops it.
        plist.removeValue(forKey: "UISupportedDevices")

        // User overrides go last so they win over anything the managed
        // edits decided, then user removals take effect on top.
        if let overrideData = options.infoPlistOverrides,
           let overrides = try? PropertyListSerialization.propertyList(
               from: overrideData, options: [], format: nil) as? [String: Any] {
            for (key, value) in overrides {
                plist[key] = value
            }
        }
        for key in options.infoPlistRemovals {
            plist.removeValue(forKey: key)
        }
        let finalIdentifier = (plist["CFBundleIdentifier"] as? String) ?? newIdentifier
        if finalIdentifier != newIdentifier {
            for key in ["WKAppBundleIdentifier", "WKCompanionAppBundleIdentifier"] {
                if plist[key] as? String == newIdentifier {
                    plist[key] = finalIdentifier
                }
            }
        }

        let updated = try PropertyListSerialization.data(fromPropertyList: plist,
                                                        format: .xml, options: 0)
        try updated.write(to: infoURL, options: .atomic)

        // Nested bundles that borrowed the original identifier keep their
        // prefix relationship after a rename, and their WatchKit targets
        // follow their own bundle.
        if finalIdentifier != currentIdentifier {
            Self.rewriteNestedIdentifiers(in: appDirectory,
                                          from: currentIdentifier,
                                          to: finalIdentifier)
        }

        // FairPlay decryption state never belongs in a resigned package.
        try? fileManager.removeItem(at: appDirectory.appendingPathComponent("SC_Info"))

        if options.removeProvisioning {
            let profile = appDirectory.appendingPathComponent("embedded.mobileprovision")
            if fileManager.fileExists(atPath: profile.path) {
                try? fileManager.removeItem(at: profile)
            }
        }

        if options.removePlugins {
            for folder in ["PlugIns", "Extensions"] {
                let target = appDirectory.appendingPathComponent(folder)
                if fileManager.fileExists(atPath: target.path) {
                    try? fileManager.removeItem(at: target)
                }
            }
        }
        if options.removeWatch {
            let target = appDirectory.appendingPathComponent("Watch")
            if fileManager.fileExists(atPath: target.path) {
                try? fileManager.removeItem(at: target)
            }
        }

        for relative in options.removeFiles {
            guard !relative.isEmpty, !relative.hasPrefix("/") else { continue }
            let components = relative.split(separator: "/").map(String.init)
            guard !components.contains("..") else { continue }
            var target = appDirectory
            for component in components {
                target = target.appendingPathComponent(component)
            }
            guard target.path.hasPrefix(appDirectory.path) else { continue }
            if fileManager.fileExists(atPath: target.path) {
                try? fileManager.removeItem(at: target)
            }
        }

        if let icon = options.iconPNG {
            replaceIcons(icon, in: appDirectory, plist: plist)
        }

        if !options.displayNameOverrides.isEmpty {
            rewriteLocalizedNameStrings(in: appDirectory, overrides: options.displayNameOverrides)
        }

        return finalIdentifier
    }

    // MARK: - Nested identifiers

    /// Rewrites `CFBundleIdentifier` in every nested code bundle that
    /// borrowed `oldIdentifier` as a prefix, and repoints that bundle's
    /// WatchKit targets, so a renamed main bundle keeps its extensions
    /// aligned.
    private static func rewriteNestedIdentifiers(in directory: URL,
                                                 from oldIdentifier: String,
                                                 to newIdentifier: String) {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(at: directory,
                                                      includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for case let url as URL in enumerator {
            guard CodeResourcesBuilder.isCodeBundleDirectory(url.lastPathComponent) else { continue }
            let plistURL = url.appendingPathComponent("Info.plist")
            guard let data = try? Data(contentsOf: plistURL),
                  var plist = (try? PropertyListSerialization.propertyList(from: data,
                                                                          options: [],
                                                                          format: nil)) as? [String: Any],
                  let current = plist["CFBundleIdentifier"] as? String,
                  current != newIdentifier,
                  current.hasPrefix(oldIdentifier) else { continue }
            let renamed = newIdentifier + String(current.dropFirst(oldIdentifier.count))
            plist["CFBundleIdentifier"] = renamed
            for key in ["WKAppBundleIdentifier", "WKCompanionAppBundleIdentifier"] {
                if plist[key] as? String == current {
                    plist[key] = renamed
                }
            }
            guard let rewritten = try? PropertyListSerialization.data(fromPropertyList: plist,
                                                                     format: .xml,
                                                                     options: 0) else { continue }
            try? rewritten.write(to: plistURL, options: .atomic)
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
        guard data.count > signature.count,
              [UInt8](data.prefix(signature.count)) == signature else {
            return false
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return false
        }
        return image.width > 0 && image.height > 0
    }

    /// Writes `png` over every icon file the bundle's Info.plist declares,
    /// falling back to the conventional AppIcon/Icon file names.
    private func replaceIcons(_ png: Data, in appDirectory: URL, plist: [String: Any]) {
        let fileManager = FileManager.default
        var names: Set<String> = []

        func collect(from icons: [String: Any]) {
            if let files = icons["CFBundleIconFiles"] as? [String] {
                names.formUnion(files)
            }
            if let files = icons["CFBundleIconFiles"] as? String {
                names.insert(files)
            }
            if let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
                collect(from: primary)
            }
        }
        if let icons = plist["CFBundleIcons"] as? [String: Any] { collect(from: icons) }
        if let icons = plist["CFBundleIcons~ipad"] as? [String: Any] { collect(from: icons) }
        if let file = plist["CFBundleIconFile"] as? String { names.insert(file) }

        // Conventional names when the plist declares nothing usable.
        if names.isEmpty {
            names = ["AppIcon60x60", "AppIcon76x76", "AppIcon83.5x83.5", "AppIcon", "Icon"]
        }

        let candidates = (try? fileManager.contentsOfDirectory(atPath: appDirectory.path)) ?? []
        for file in candidates where file.lowercased().hasSuffix(".png") {
            let base = file.replacingOccurrences(of: ".png", with: "")
            let matches = names.contains { name in
                base == name || base.hasPrefix("\(name)@") || base.hasPrefix("\(name).")
            }
            guard matches else { continue }
            try? png.write(to: appDirectory.appendingPathComponent(file),
                           options: .atomic)
        }
    }

    // MARK: - Localized names

    /// Applies display-name substitutions to every `InfoPlist.strings`
    /// file in the bundle's language folders.
    private func rewriteLocalizedNameStrings(in appDirectory: URL,
                                             overrides: [String: String]) {
        let fileManager = FileManager.default
        guard let contents = try? fileManager.contentsOfDirectory(atPath: appDirectory.path) else {
            return
        }
        for item in contents {
            guard item.hasSuffix(".lproj") else { continue }
            let folder = appDirectory.appendingPathComponent(item)
            let stringsURL = folder.appendingPathComponent("InfoPlist.strings")
            guard let raw = try? Data(contentsOf: stringsURL) else { continue }
            guard let text = String(data: raw, encoding: .utf8)
                ?? String(data: raw, encoding: .utf16) else { continue }

            var updated = text
            for (key, value) in overrides {
                // "CFBundleDisplayName" = "Old Name";
                let pattern = "\"\(key)\"\\s*=\\s*\"[^\"]*\";"
                if let regex = try? NSRegularExpression(pattern: pattern) {
                    let range = NSRange(updated.startIndex..., in: updated)
                    updated = regex.stringByReplacingMatches(
                        in: updated, range: range,
                        withTemplate: "\"\(key)\" = \"\(value)\";")
                }
            }
            guard updated != text else { continue }
            let encoding: String.Encoding = raw.starts(with: [0xFF, 0xFE]) || raw.starts(with: [0xFE, 0xFF])
                ? .utf16 : .utf8
            try? updated.data(using: encoding)?.write(to: stringsURL, options: .atomic)
        }
    }
}
