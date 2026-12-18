import Foundation

/// Metadata about the app bundle inside a package.
public struct AppBundleInfo: Codable, Hashable, Sendable {
    /// An app extension found under `PlugIns/`.
    public struct Extension: Codable, Hashable, Sendable {
        public let bundleIdentifier: String
        public let name: String
        public let versionString: String?
    }

    public let bundleIdentifier: String
    public let displayName: String
    public let versionString: String
    public let buildVersion: String
    public let executableName: String?
    public let minimumOSVersion: String?
    /// URL schemes the app registers, used by the tools UI.
    public let urlSchemes: [String]
    /// Bundle identifiers of embedded app extensions.
    public let extensions: [Extension]
    /// Whether the package already carries `embedded.mobileprovision`.
    public let hasEmbeddedProfile: Bool
    /// Path of the `.app` directory inside the archive.
    public let appDirectory: String

    public init(bundleIdentifier: String, displayName: String,
                versionString: String, buildVersion: String,
                executableName: String? = nil, minimumOSVersion: String? = nil,
                urlSchemes: [String] = [], extensions: [Extension] = [],
                hasEmbeddedProfile: Bool = false, appDirectory: String) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.versionString = versionString
        self.buildVersion = buildVersion
        self.executableName = executableName
        self.minimumOSVersion = minimumOSVersion
        self.urlSchemes = urlSchemes
        self.extensions = extensions
        self.hasEmbeddedProfile = hasEmbeddedProfile
        self.appDirectory = appDirectory
    }
}

/// Reads an IPA or TIPA package and describes the app bundle inside it.
///
/// Both formats are ZIP archives whose payload is `Payload/<Name>.app/`.
/// Inspection extracts only the small metadata plists — the app's own
/// `Info.plist`, each extension's `Info.plist`, and the presence of an
/// embedded provisioning profile — so the library can show what a package
/// contains before anything is signed or installed.
public struct IPAInspector: Sendable {
    public enum InspectError: Error, Equatable {
        case notAPackage
        case missingAppBundle
        case unreadableInfoPlist(String)
    }

    public init() {}

    /// Inspects package bytes.
    public func inspect(_ packageData: Data) throws -> AppBundleInfo {
        let archive: ZipArchiveReader
        do {
            archive = try ZipArchiveReader(data: packageData)
        } catch {
            throw InspectError.notAPackage
        }
        return try inspect(archive)
    }

    /// Inspects a package on disk.
    public func inspect(contentsOf url: URL) throws -> AppBundleInfo {
        try inspect(try ZipArchiveReader(contentsOf: url))
    }

    /// Inspects an already-open archive.
    public func inspect(_ archive: ZipArchiveReader) throws -> AppBundleInfo {
        guard let appDirectory = findAppBundle(in: archive) else {
            throw InspectError.missingAppBundle
        }

        let infoPlistName = appDirectory + "Info.plist"
        guard let infoEntry = archive.entry(named: infoPlistName),
              let infoData = try? archive.extract(infoEntry),
              let plist = try? PropertyListSerialization.propertyList(from: infoData,
                                                                     options: [],
                                                                     format: nil),
              let info = plist as? [String: Any] else {
            throw InspectError.unreadableInfoPlist(infoPlistName)
        }

        guard let bundleIdentifier = info["CFBundleIdentifier"] as? String else {
            throw InspectError.unreadableInfoPlist("CFBundleIdentifier missing")
        }

        let displayName = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? bundleIdentifier
        let versionString = (info["CFBundleShortVersionString"] as? String) ?? "0"
        let buildVersion = (info["CFBundleVersion"] as? String) ?? "0"
        let executable = info["CFBundleExecutable"] as? String
        let minimumOS = info["MinimumOSVersion"] as? String

        var schemes: [String] = []
        if let urlTypes = info["CFBundleURLTypes"] as? [[String: Any]] {
            for entry in urlTypes {
                if let entrySchemes = entry["CFBundleURLSchemes"] as? [String] {
                    schemes.append(contentsOf: entrySchemes)
                }
            }
        }

        let extensions = inspectExtensions(in: archive, appDirectory: appDirectory)
        let hasProfile = archive.entry(named: appDirectory + "embedded.mobileprovision") != nil

        return AppBundleInfo(
            bundleIdentifier: bundleIdentifier,
            displayName: displayName,
            versionString: versionString,
            buildVersion: buildVersion,
            executableName: executable,
            minimumOSVersion: minimumOS,
            urlSchemes: Array(Set(schemes)).sorted(),
            extensions: extensions,
            hasEmbeddedProfile: hasProfile,
            appDirectory: appDirectory
        )
    }

    /// Finds the `Payload/<Something>.app/` directory in an archive.
    public func findAppBundle(in archive: ZipArchiveReader) -> String? {
        var candidates = Set<String>()
        for entry in archive.allEntries {
            let name = entry.name
            guard name.hasPrefix("Payload/") else { continue }
            let rest = name.dropFirst("Payload/".count)
            guard let slash = rest.firstIndex(of: "/") else { continue }
            let folder = rest[rest.startIndex...slash]
            if folder.hasSuffix(".app/") {
                candidates.insert("Payload/" + folder)
            }
        }
        // A package holds exactly one app; if several appear (malformed or
        // multi-app archives) take the first alphabetically for stability.
        return candidates.sorted().first
    }

    // MARK: - Extensions

    private func inspectExtensions(in archive: ZipArchiveReader,
                                   appDirectory: String) -> [AppBundleInfo.Extension] {
        let pluginsPrefix = appDirectory + "PlugIns/"
        var seen = Set<String>()
        var results: [AppBundleInfo.Extension] = []

        for entry in archive.allEntries where entry.name.hasPrefix(pluginsPrefix)
            && entry.name.hasSuffix(".appex/Info.plist") {
            guard let data = try? archive.extract(entry),
                  let plist = try? PropertyListSerialization.propertyList(from: data,
                                                                         options: [],
                                                                         format: nil),
                  let info = plist as? [String: Any],
                  let identifier = info["CFBundleIdentifier"] as? String,
                  !seen.contains(identifier) else { continue }
            seen.insert(identifier)
            results.append(AppBundleInfo.Extension(
                bundleIdentifier: identifier,
                name: (info["CFBundleDisplayName"] as? String)
                    ?? (info["CFBundleName"] as? String)
                    ?? identifier,
                versionString: info["CFBundleShortVersionString"] as? String
            ))
        }
        return results.sorted { $0.bundleIdentifier < $1.bundleIdentifier }
    }
}
