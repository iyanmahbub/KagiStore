//
//  IPAInspector.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Metadata about the app bundle inside a package.
public struct AppBundleInfo: Codable, Hashable, Sendable {
    public struct PrivacyUsageDescription: Codable, Hashable, Sendable, Identifiable {
        public let key: String
        public let reason: String

        public var id: String { key }

        public init(key: String, reason: String) {
            self.key = key
            self.reason = reason
        }
    }

    /// A separately provisioned app or app extension nested in the main bundle.
    public struct Extension: Codable, Hashable, Sendable {
        public let bundleIdentifier: String
        public let name: String
        public let versionString: String?
        public let minimumOSVersion: String?
        public let architectures: [String]?

        public init(
            bundleIdentifier: String, name: String, versionString: String?,
            minimumOSVersion: String? = nil, architectures: [String]? = nil
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.name = name
            self.versionString = versionString
            self.minimumOSVersion = minimumOSVersion
            self.architectures = architectures
        }
    }

    public let bundleIdentifier: String
    public let displayName: String
    public let versionString: String
    public let buildVersion: String
    public let executableName: String?
    public let minimumOSVersion: String?
    /// URL schemes the app registers, used by the tools UI.
    public let urlSchemes: [String]
    /// Bundle identifiers of independently provisioned nested apps and extensions.
    public let extensions: [Extension]
    /// Whether the package already carries `embedded.mobileprovision`.
    public let hasEmbeddedProfile: Bool
    /// Path of the `.app` directory inside the archive.
    public let appDirectory: String
    /// CPU architectures the main executable declares, when readable.
    public let architectures: [String]?
    /// Whether the executable's text is still FairPlay-encrypted.
    public let isEncrypted: Bool?
    /// Dynamic libraries the executable links outside the system paths —
    /// the tell-tale of an injected tweak.
    public let linkedLibraries: [String]?
    /// Info.plist declarations only; they do not prove runtime access or consent.
    public let privacyUsageDescriptions: [PrivacyUsageDescription]?
    public let backgroundModes: [String]?
    public let supportedDeviceFamilies: [String]?
    public let fileSharingEnabled: Bool?
    public let builtWithSDK: String?
    public let builtWithXcode: String?

    public init(
        bundleIdentifier: String, displayName: String,
        versionString: String, buildVersion: String,
        executableName: String? = nil, minimumOSVersion: String? = nil,
        urlSchemes: [String] = [], extensions: [Extension] = [],
        hasEmbeddedProfile: Bool = false, appDirectory: String,
        architectures: [String]? = nil, isEncrypted: Bool? = nil,
        linkedLibraries: [String]? = nil,
        privacyUsageDescriptions: [PrivacyUsageDescription]? = nil,
        backgroundModes: [String]? = nil,
        supportedDeviceFamilies: [String]? = nil,
        fileSharingEnabled: Bool? = nil,
        builtWithSDK: String? = nil,
        builtWithXcode: String? = nil
    ) {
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
        self.architectures = architectures
        self.isEncrypted = isEncrypted
        self.linkedLibraries = linkedLibraries
        self.privacyUsageDescriptions = privacyUsageDescriptions
        self.backgroundModes = backgroundModes
        self.supportedDeviceFamilies = supportedDeviceFamilies
        self.fileSharingEnabled = fileSharingEnabled
        self.builtWithSDK = builtWithSDK
        self.builtWithXcode = builtWithXcode
    }
}

/// Reads an IPA or TIPA package and describes the app bundle inside it.
///
/// Both formats are ZIP archives whose payload is `Payload/<Name>.app/`.
/// Inspection extracts only the small metadata plists — the app's own
/// `Info.plist`, each nested app/extension's `Info.plist`, and the presence
/// of an embedded provisioning profile — so the library can show what a package
/// contains before anything is signed or installed.
public struct IPAInspector: Sendable {
    public enum InspectError: LocalizedError, Equatable {
        case notAPackage
        case missingAppBundle
        case unsupportedBundleLayout(String)
        case unreadableInfoPlist(String)
        case malformedExtensionInfoPlist(String)

        public var errorDescription: String? {
            switch self {
            case .notAPackage:
                return "The selected file is not a readable IPA or TIPA archive."
            case .missingAppBundle:
                return "The archive does not contain a Payload app bundle."
            case .unsupportedBundleLayout(let path):
                return "Unsupported IPA bundle layout at \(path). "
                    + "KagiStore requires iOS bundles with Info.plist at the .app root; "
                    + "macOS-style Contents/Info.plist and ambiguous app roots are not supported."
            case .unreadableInfoPlist(let path):
                return "The app metadata is missing or unreadable: \(path)."
            case .malformedExtensionInfoPlist(let path):
                return "A nested app bundle has missing, malformed, or duplicate bundle metadata: \(path)."
            }
        }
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

    /// Inspects a package on disk using file-backed ZIP metadata and bounded
    /// reads for the small plist members. Large executable members are not
    /// loaded merely to inspect a package.
    public func inspect(contentsOf url: URL) throws -> AppBundleInfo {
        let archive = try FileBackedZipArchiveReader(contentsOf: url)
        let entryNames = archive.entries.map(\.name)
        try rejectUnsupportedContentsLayout(entryNames: entryNames)
        guard let appDirectory = try appBundleDirectory(entryNames: entryNames) else {
            throw InspectError.missingAppBundle
        }
        let infoName = appDirectory + "Info.plist"
        guard let infoData = try? archive.readEntry(named: infoName, maximumBytes: 8 * 1_024 * 1_024),
            let plist = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil),
            let info = plist as? [String: Any],
            let bundleIdentifier = info["CFBundleIdentifier"] as? String
        else {
            throw InspectError.unreadableInfoPlist(infoName)
        }
        let displayName =
            (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? bundleIdentifier
        let versionString = (info["CFBundleShortVersionString"] as? String) ?? "0"
        let buildVersion = (info["CFBundleVersion"] as? String) ?? "0"
        let executable = info["CFBundleExecutable"] as? String
        let minimumOS = info["MinimumOSVersion"] as? String
        let schemes = ((info["CFBundleURLTypes"] as? [[String: Any]]) ?? [])
            .flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        let declared = Self.declaredMetadata(from: info)
        var seenExtensions = Set<String>()
        var extensions: [AppBundleInfo.Extension] = []
        for entry in archive.entries where entry.name.hasPrefix(appDirectory)
            && entry.name.hasSuffix("/Info.plist")
        {
            let components = entry.name.split(separator: "/").map(String.init)
            guard components.count >= 3,
                let bundleName = components.dropLast().last,
                bundleName.hasSuffix(".app") || bundleName.hasSuffix(".appex")
            else { continue }
            let bundlePath = components.dropLast().joined(separator: "/") + "/"
            guard bundlePath != appDirectory else { continue }
            guard let data = try? archive.readEntry(
                    named: entry.name, maximumBytes: 8 * 1_024 * 1_024),
                let plist = try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil),
                let item = plist as? [String: Any],
                let identifier = item["CFBundleIdentifier"] as? String,
                BundleIdentifierPolicy.isValid(identifier),
                seenExtensions.insert(identifier).inserted
            else { throw InspectError.malformedExtensionInfoPlist(entry.name) }
            let executable = item["CFBundleExecutable"] as? String
            let extensionArchitectures: [String]? = {
                guard let executable, !executable.isEmpty,
                    executable != ".", executable != "..",
                    !executable.contains("/"), !executable.contains("\\")
                else { return nil }
                guard let binary = try? archive.readEntry(
                    named: bundlePath + executable, maximumBytes: 64 * 1_024 * 1_024)
                else { return nil }
                return Self.executableFacts(from: binary)?.architectures
            }()
            extensions.append(AppBundleInfo.Extension(
                bundleIdentifier: identifier,
                name: (item["CFBundleDisplayName"] as? String)
                    ?? (item["CFBundleName"] as? String)
                    ?? identifier,
                versionString: item["CFBundleShortVersionString"] as? String,
                minimumOSVersion: item["MinimumOSVersion"] as? String,
                architectures: extensionArchitectures))
        }
        let hasProfile = archive.entries.contains { $0.name == appDirectory + "embedded.mobileprovision" }
        var architectures: [String]?
        var encrypted: Bool?
        var linkedLibraries: [String]?
        if let executable,
            let binary = try? archive.readEntry(
                named: appDirectory + executable,
                maximumBytes: 64 * 1_024 * 1_024),
            let facts = Self.executableFacts(from: binary)
        {
            architectures = facts.architectures
            encrypted = facts.encrypted
            linkedLibraries = facts.linkedLibraries
        }
        return AppBundleInfo(
            bundleIdentifier: bundleIdentifier,
            displayName: displayName,
            versionString: versionString,
            buildVersion: buildVersion,
            executableName: executable,
            minimumOSVersion: minimumOS,
            urlSchemes: Array(
                Set(schemes)
                    .filter { $0.utf8.count <= 255 }
                    .sorted()
                    .prefix(128)),
            extensions: extensions.sorted { $0.bundleIdentifier < $1.bundleIdentifier },
            hasEmbeddedProfile: hasProfile,
            appDirectory: appDirectory,
            architectures: architectures,
            isEncrypted: encrypted,
            linkedLibraries: linkedLibraries,
            privacyUsageDescriptions: declared.privacy,
            backgroundModes: declared.backgroundModes,
            supportedDeviceFamilies: declared.deviceFamilies,
            fileSharingEnabled: declared.fileSharingEnabled,
            builtWithSDK: declared.sdk,
            builtWithXcode: declared.xcode)
    }

    /// Inspects an already-open archive.
    public func inspect(_ archive: ZipArchiveReader) throws -> AppBundleInfo {
        let entryNames = archive.allEntries.map(\.name)
        try rejectUnsupportedContentsLayout(entryNames: entryNames)
        guard let appDirectory = try appBundleDirectory(entryNames: entryNames) else {
            throw InspectError.missingAppBundle
        }

        let infoPlistName = appDirectory + "Info.plist"
        guard let infoEntry = archive.entry(named: infoPlistName),
            let infoData = try? archive.extract(infoEntry),
            let plist = try? PropertyListSerialization.propertyList(
                from: infoData,
                options: [],
                format: nil),
            let info = plist as? [String: Any]
        else {
            throw InspectError.unreadableInfoPlist(infoPlistName)
        }

        guard let bundleIdentifier = info["CFBundleIdentifier"] as? String else {
            throw InspectError.unreadableInfoPlist("CFBundleIdentifier missing")
        }

        let displayName =
            (info["CFBundleDisplayName"] as? String)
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
        let declared = Self.declaredMetadata(from: info)

        let extensions = try inspectExtensions(in: archive, appDirectory: appDirectory)
        let hasProfile = archive.entry(named: appDirectory + "embedded.mobileprovision") != nil

        // The executable facts are best-effort: a missing or unreadable
        // binary leaves them unset rather than failing the inspection.
        var architectures: [String]?
        var isEncrypted: Bool?
        var linkedLibraries: [String]?
        if let executable,
            let binary = try? archive.extract(name: appDirectory + executable),
            let facts = Self.executableFacts(from: binary)
        {
            architectures = facts.architectures
            isEncrypted = facts.encrypted
            linkedLibraries = facts.linkedLibraries
        }

        return AppBundleInfo(
            bundleIdentifier: bundleIdentifier,
            displayName: displayName,
            versionString: versionString,
            buildVersion: buildVersion,
            executableName: executable,
            minimumOSVersion: minimumOS,
            urlSchemes: Array(
                Set(schemes)
                    .filter { $0.utf8.count <= 255 }
                    .sorted()
                    .prefix(128)),
            extensions: extensions,
            hasEmbeddedProfile: hasProfile,
            appDirectory: appDirectory,
            architectures: architectures,
            isEncrypted: isEncrypted,
            linkedLibraries: linkedLibraries,
            privacyUsageDescriptions: declared.privacy,
            backgroundModes: declared.backgroundModes,
            supportedDeviceFamilies: declared.deviceFamilies,
            fileSharingEnabled: declared.fileSharingEnabled,
            builtWithSDK: declared.sdk,
            builtWithXcode: declared.xcode
        )
    }

    private struct DeclaredMetadata {
        let privacy: [AppBundleInfo.PrivacyUsageDescription]
        let backgroundModes: [String]
        let deviceFamilies: [String]
        let fileSharingEnabled: Bool
        let sdk: String?
        let xcode: String?
    }

    /// Extracts a small, bounded summary of Info.plist declarations. These
    /// values are descriptive only; none are treated as permission grants.
    private static func declaredMetadata(from info: [String: Any]) -> DeclaredMetadata {
        let privacy = info.keys.sorted().compactMap {
            key -> AppBundleInfo.PrivacyUsageDescription? in
            guard key.hasSuffix("UsageDescription"), key.utf8.count <= 255,
                let reason = info[key] as? String
            else { return nil }
            return AppBundleInfo.PrivacyUsageDescription(
                key: key, reason: String(reason.prefix(2_048)))
        }.prefix(64)
        let backgroundModes = Array(Set((info["UIBackgroundModes"] as? [String] ?? [])
            .filter { !$0.isEmpty && $0.utf8.count <= 128 }
            .prefix(64))).sorted()
        let familyNames = [
            1: "iPhone",
            2: "iPad",
            3: "Apple TV",
            4: "Apple Watch",
            6: "Mac",
            7: "Apple Vision",
        ]
        let deviceFamilies = Array(Set((info["UIDeviceFamily"] as? [Int] ?? [])
            .prefix(16)
            .map { familyNames[$0] ?? "Device family \($0)" })).sorted()
        let fileSharingEnabled = (info["UIFileSharingEnabled"] as? Bool ?? false)
            || (info["LSSupportsOpeningDocumentsInPlace"] as? Bool ?? false)
        func boundedString(_ key: String) -> String? {
            guard let value = info[key] as? String, value.utf8.count <= 128 else { return nil }
            return value
        }
        let sdk = boundedString("DTSDKName")
            ?? [boundedString("DTPlatformName"), boundedString("DTPlatformVersion")]
                .compactMap { $0 }
                .joined(separator: " ")
        return DeclaredMetadata(
            privacy: Array(privacy),
            backgroundModes: backgroundModes,
            deviceFamilies: deviceFamilies,
            fileSharingEnabled: fileSharingEnabled,
            sdk: sdk.isEmpty ? nil : sdk,
            xcode: boundedString("DTXcode"))
    }

    // MARK: - Executable facts

    private struct ExecutableFacts {
        let architectures: [String]
        let encrypted: Bool
        let linkedLibraries: [String]
    }

    /// Reads architecture, encryption, and linked-library signals from a
    /// thin or universal Mach-O executable.
    private static func executableFacts(from data: Data) -> ExecutableFacts? {
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { return nil }

        var slices: [(offset: Int, size: Int)] = []
        var archs: [String] = []
        let magicBE = readU32(bytes, at: 0, littleEndian: false)
        if magicBE == 0xCAFEBABE || magicBE == 0xCAFEBABF {
            guard bytes.count >= 8 else { return nil }
            let count = Int(readU32(bytes, at: 4, littleEndian: false))
            guard count > 0, count < 32 else { return nil }
            for index in 0..<count {
                let base = 8 + index * 20
                guard base + 20 <= bytes.count else { break }
                let cpuType = readU32(bytes, at: base, littleEndian: false)
                let cpuSubtype = readU32(bytes, at: base + 4, littleEndian: false)
                let offset = Int(readU32(bytes, at: base + 8, littleEndian: false))
                let size = Int(readU32(bytes, at: base + 12, littleEndian: false))
                archs.append(architectureName(cpuType, subtype: cpuSubtype))
                if offset >= 0, size > 0, offset + size <= bytes.count {
                    slices.append((offset, size))
                }
            }
        } else {
            slices.append((0, bytes.count))
        }

        // Facts come from the first arm64 slice when one exists, since
        // that is the slice the device actually runs.
        let preferred =
            slices.first { slice in
                architectureIndex(bytes, at: slice.offset)?.hasPrefix("arm64") == true
            } ?? slices.first
        guard let slice = preferred else { return nil }

        var encrypted = false
        var dylibs: [String] = []
        if let header = thinHeader(bytes: bytes, at: slice.offset, limit: slice.offset + slice.size) {
            if archs.isEmpty {
                archs.append(architectureName(header.cpuType, subtype: header.cpuSubtype))
            }
            encrypted = header.encrypted
            dylibs = header.dylibPaths.filter { path in
                !path.hasPrefix("/usr/lib/") && !path.hasPrefix("/System/")
            }
        }

        guard !archs.isEmpty else { return nil }
        return ExecutableFacts(
            architectures: archs,
            encrypted: encrypted,
            linkedLibraries: Array(Set(dylibs)).sorted())
    }

    private struct ThinHeader {
        let cpuType: UInt32
        let cpuSubtype: UInt32
        let encrypted: Bool
        let dylibPaths: [String]
    }

    private static func thinHeader(
        bytes: [UInt8], at offset: Int,
        limit: Int
    ) -> ThinHeader? {
        guard offset + 32 <= bytes.count else { return nil }
        let magic = readU32(bytes, at: offset, littleEndian: true)
        guard magic == 0xFEEDFACF || magic == 0xFEEDFACE else { return nil }
        let cpuType = readU32(bytes, at: offset + 4, littleEndian: true)
        let cpuSubtype = readU32(bytes, at: offset + 8, littleEndian: true)
        let commandCount = Int(readU32(bytes, at: offset + 16, littleEndian: true))
        let commandBytes = Int(readU32(bytes, at: offset + 20, littleEndian: true))
        guard commandBytes >= 0, offset + 32 + commandBytes <= bytes.count,
            commandCount < 4096
        else { return nil }

        var encrypted = false
        var dylibs: [String] = []
        var cursor = offset + 32
        let commandsEnd = cursor + commandBytes
        for _ in 0..<commandCount {
            guard cursor + 8 <= commandsEnd else { break }
            let command = readU32(bytes, at: cursor, littleEndian: true)
            let commandSize = Int(readU32(bytes, at: cursor + 4, littleEndian: true))
            guard commandSize >= 8, cursor + commandSize <= commandsEnd else { break }

            switch command {
            case 0x21, 0x2C:  // LC_ENCRYPTION_INFO / _64
                if commandSize >= 20 {
                    let cryptID = readU32(bytes, at: cursor + 16, littleEndian: true)
                    encrypted = cryptID != 0
                }
            case 0xC, 0x8000_0018, 0x8000_001F, 0x8000_0023:
                // LC_LOAD_DYLIB family: the name offset sits at +8.
                let nameOffset = Int(readU32(bytes, at: cursor + 8, littleEndian: true))
                if nameOffset >= 24, nameOffset < commandSize {
                    let start = cursor + nameOffset
                    let end = cursor + commandSize
                    var stop = start
                    while stop < end, bytes[stop] != 0 { stop += 1 }
                    if stop > start {
                        dylibs.append(String(decoding: bytes[start..<stop], as: UTF8.self))
                    }
                }
            default:
                break
            }
            cursor += commandSize
        }
        return ThinHeader(
            cpuType: cpuType, cpuSubtype: cpuSubtype,
            encrypted: encrypted, dylibPaths: dylibs)
    }

    private static func readU32(
        _ bytes: [UInt8], at offset: Int,
        littleEndian: Bool
    ) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        let b0 = UInt32(bytes[offset])
        let b1 = UInt32(bytes[offset + 1])
        let b2 = UInt32(bytes[offset + 2])
        let b3 = UInt32(bytes[offset + 3])
        return littleEndian
            ? b3 << 24 | b2 << 16 | b1 << 8 | b0
            : b0 << 24 | b1 << 16 | b2 << 8 | b3
    }

    private static func architectureName(
        _ cpuType: UInt32,
        subtype: UInt32
    ) -> String {
        switch cpuType {
        case 0x0100_000C:
            // ARM64E is the pointer-authenticated variant.
            return subtype == 2 ? "arm64e" : "arm64"
        case 0x0200_000C: return "arm64_32"
        case 0x0100_0007: return "x86_64"
        case 0x0000_000C: return "armv7"
        case 0x0000_0007: return "i386"
        default: return String(format: "cpu-0x%08x", cpuType)
        }
    }

    private static func architectureIndex(
        _ bytes: [UInt8],
        at offset: Int
    ) -> String? {
        guard offset + 12 <= bytes.count else { return nil }
        let magic = readU32(bytes, at: offset, littleEndian: true)
        guard magic == 0xFEEDFACF || magic == 0xFEEDFACE else { return nil }
        let cpuType = readU32(bytes, at: offset + 4, littleEndian: true)
        let cpuSubtype = readU32(bytes, at: offset + 8, littleEndian: true)
        return architectureName(cpuType, subtype: cpuSubtype)
    }

    /// Finds the unique `Payload/<Something>.app/` directory in an archive.
    /// Ambiguous archives return nil; inspection reports a diagnostic instead
    /// of selecting one app arbitrarily.
    public func findAppBundle(in archive: ZipArchiveReader) -> String? {
        let entryNames = archive.allEntries.map(\.name)
        do {
            try rejectUnsupportedContentsLayout(entryNames: entryNames)
        } catch {
            return nil
        }
        let candidates = rootAppBundleCandidates(entryNames: entryNames)
        return candidates.count == 1 ? candidates.first : nil
    }

    private func appBundleDirectory(entryNames: [String]) throws -> String? {
        let candidates = rootAppBundleCandidates(entryNames: entryNames)
        guard candidates.count <= 1 else {
            throw InspectError.unsupportedBundleLayout(
                "multiple root app bundles were found: "
                    + candidates.joined(separator: ", "))
        }
        return candidates.first
    }

    private func rootAppBundleCandidates(entryNames: [String]) -> [String] {
        let candidates = entryNames.compactMap { name -> String? in
            let components = name.split(separator: "/")
            guard components.count >= 2,
                components[0] == "Payload",
                components[1].hasSuffix(".app")
            else { return nil }
            return "Payload/\(components[1])/"
        }
        return Array(Set(candidates)).sorted()
    }

    private func rejectUnsupportedContentsLayout(entryNames: [String]) throws {
        let contentsInfoPaths = entryNames.filter { path in
            path == "Contents/Info.plist"
                || (path.hasPrefix("Payload/")
                    && path.hasSuffix("/Contents/Info.plist"))
        }.sorted()
        guard let contentsInfoPath = contentsInfoPaths.first else { return }

        let bundlePath: String
        if contentsInfoPath == "Contents/Info.plist" {
            bundlePath = ""
        } else {
            bundlePath = String(contentsInfoPath.dropLast("/Contents/Info.plist".count))
        }
        let rootInfoPath = bundlePath.isEmpty ? "" : bundlePath + "/Info.plist"
        let diagnostic: String
        if !rootInfoPath.isEmpty, entryNames.contains(rootInfoPath) {
            diagnostic = rootInfoPath + " and " + contentsInfoPath
        } else {
            diagnostic = contentsInfoPath
        }
        throw InspectError.unsupportedBundleLayout(diagnostic)
    }

    // MARK: - Extensions

    private func inspectExtensions(
        in archive: ZipArchiveReader,
        appDirectory: String
    ) throws -> [AppBundleInfo.Extension] {
        var seen = Set<String>()
        var results: [AppBundleInfo.Extension] = []
        for entry in archive.allEntries where entry.name.hasPrefix(appDirectory)
            && entry.name.hasSuffix("/Info.plist")
        {
            let components = entry.name.split(separator: "/").map(String.init)
            guard components.count >= 3,
                let bundleName = components.dropLast().last,
                bundleName.hasSuffix(".app") || bundleName.hasSuffix(".appex")
            else { continue }
            let bundlePath = components.dropLast().joined(separator: "/") + "/"
            guard bundlePath != appDirectory else { continue }
            guard let data = try? archive.extract(entry),
                let plist = try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil),
                let info = plist as? [String: Any],
                let identifier = info["CFBundleIdentifier"] as? String,
                BundleIdentifierPolicy.isValid(identifier),
                seen.insert(identifier).inserted
            else { throw InspectError.malformedExtensionInfoPlist(entry.name) }
            let executable = info["CFBundleExecutable"] as? String
            let architectures: [String]? = {
                guard let executable, !executable.isEmpty,
                    executable != ".", executable != "..",
                    !executable.contains("/"), !executable.contains("\\")
                else { return nil }
                guard let binary = try? archive.extract(name: bundlePath + executable)
                else { return nil }
                return Self.executableFacts(from: binary)?.architectures
            }()
            results.append(AppBundleInfo.Extension(
                bundleIdentifier: identifier,
                name: (info["CFBundleDisplayName"] as? String)
                    ?? (info["CFBundleName"] as? String)
                    ?? identifier,
                versionString: info["CFBundleShortVersionString"] as? String,
                minimumOSVersion: info["MinimumOSVersion"] as? String,
                architectures: architectures))
        }
        return results.sorted { $0.bundleIdentifier < $1.bundleIdentifier }
    }
}
