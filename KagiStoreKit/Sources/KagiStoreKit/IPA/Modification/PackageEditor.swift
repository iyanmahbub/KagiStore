import Foundation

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
    /// Drop `CFBundleURLTypes` so the app registers no URL schemes.
    public var removeURLSchemes: Bool
    /// Remove `embedded.mobileprovision` before signing re-embeds a fresh one.
    public var removeProvisioning: Bool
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
                removeURLSchemes: Bool = false, removeProvisioning: Bool = false,
                removeFiles: [String] = [], displayNameOverrides: [String: String] = [:],
                iconPNG: Data? = nil, bundleIdentifierSuffix: String? = nil) {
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
        self.removeURLSchemes = removeURLSchemes
        self.removeProvisioning = removeProvisioning
        self.removeFiles = removeFiles
        self.displayNameOverrides = displayNameOverrides
        self.iconPNG = iconPNG
        self.bundleIdentifierSuffix = bundleIdentifierSuffix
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
    }

    public init() {}

    /// Applies `options` to the app bundle at `appDirectory`.
    /// Returns the bundle identifier the app now declares.
    @discardableResult
    public func apply(_ options: PackageEditOptions,
                      to appDirectory: URL) throws -> String {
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
        if options.removeURLSchemes {
            plist.removeValue(forKey: "CFBundleURLTypes")
        }

        let currentIdentifier = (plist["CFBundleIdentifier"] as? String) ?? ""
        let newIdentifier = options.resolvedBundleIdentifier(current: currentIdentifier)
        if newIdentifier != currentIdentifier {
            plist["CFBundleIdentifier"] = newIdentifier
        }

        let updated = try PropertyListSerialization.data(fromPropertyList: plist,
                                                        format: .xml, options: 0)
        try updated.write(to: infoURL, options: .atomic)

        if options.removeProvisioning {
            let profile = appDirectory.appendingPathComponent("embedded.mobileprovision")
            if fileManager.fileExists(atPath: profile.path) {
                try? fileManager.removeItem(at: profile)
            }
        }

        for relative in options.removeFiles {
            guard !relative.isEmpty, !relative.hasPrefix("/") else { continue }
            let components = relative.split(separator: "/").map(String.init)
            guard !components.contains("..") else { continue }
            var target = appDirectory
            for component in components { target.appendingPathComponent(component) }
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

        return newIdentifier
    }

    // MARK: - Icons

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
