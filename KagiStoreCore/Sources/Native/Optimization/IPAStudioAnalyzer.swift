// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO

/// Reusable size buckets for the contents of an application bundle inside an IPA.
public struct IPAArchiveSizeBreakdown: Codable, Equatable, Sendable {
    public let ipaBytes: Int64
    public let appBundleBytes: Int64
    public let executableBytes: Int64
    public let frameworkBytes: Int64
    public let watchAppBytes: Int64
    public let localizationBytes: Int64
    public let assetBytes: Int64
    public let otherBytes: Int64

    public init(
        ipaBytes: Int64,
        appBundleBytes: Int64,
        executableBytes: Int64,
        frameworkBytes: Int64,
        watchAppBytes: Int64,
        localizationBytes: Int64,
        assetBytes: Int64,
        otherBytes: Int64
    ) {
        self.ipaBytes = ipaBytes
        self.appBundleBytes = appBundleBytes
        self.executableBytes = executableBytes
        self.frameworkBytes = frameworkBytes
        self.watchAppBytes = watchAppBytes
        self.localizationBytes = localizationBytes
        self.assetBytes = assetBytes
        self.otherBytes = otherBytes
    }

    /// Partitions safe archive entries into exclusive categories whose sum equals appBundleBytes.
    public static func measure(
        entries: [ZipArchiveService.Entry],
        appBundlePath: String,
        executablePath: String,
        ipaBytes: Int64
    ) -> Self {
        let root = normalizedPath(appBundlePath)
        let executable = normalizedPath(executablePath)
        var appBytes: Int64 = 0
        var executableBytes: Int64 = 0
        var frameworkBytes: Int64 = 0
        var watchBytes: Int64 = 0
        var localizationBytes: Int64 = 0
        var assetBytes: Int64 = 0
        var otherBytes: Int64 = 0

        for entry in entries where !entry.isDirectory {
            let path = normalizedPath(entry.path)
            guard path.hasPrefix(root + "/") else { continue }
            let size = Int64(entry.data.count)
            appBytes += size
            let relative = String(path.dropFirst(root.count + 1))
            let components = relative.split(separator: "/").map(String.init)
            let lowerComponents = components.map { $0.lowercased() }

            if path == executable {
                executableBytes += size
            } else if lowerComponents.contains("watch")
                        || lowerComponents.contains(where: { $0.hasSuffix(".watchkitapp") }) {
                watchBytes += size
            } else if lowerComponents.contains(where: { $0.hasSuffix(".lproj") }) {
                localizationBytes += size
            } else if lowerComponents.contains("frameworks")
                        || lowerComponents.contains(where: { $0.hasSuffix(".framework") }) {
                frameworkBytes += size
            } else if lowerComponents.contains("assets")
                        || lowerComponents.contains(where: { $0.hasSuffix(".car") }) {
                assetBytes += size
            } else {
                otherBytes += size
            }
        }

        return Self(
            ipaBytes: ipaBytes,
            appBundleBytes: appBytes,
            executableBytes: executableBytes,
            frameworkBytes: frameworkBytes,
            watchAppBytes: watchBytes,
            localizationBytes: localizationBytes,
            assetBytes: assetBytes,
            otherBytes: otherBytes
        )
    }

    private static func normalizedPath(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
    }
}

/// Sendable static metadata extracted from an IPA without changing its archive contents.
public struct IPAStudioReport: Codable, Equatable, Sendable {
    public let fileName: String
    public let bundleIdentifier: String
    public let displayName: String
    public let version: String
    public let minimumOSVersion: String?
    public let supportedDevices: [String]
    public let urlSchemes: [String]
    public let extensionBundleIdentifiers: [String]
    public let architectures: [String]
    public let buildMetadata: [MachOBuildMetadata]
    public let encryptedSliceCount: Int
    public let linkedLibraries: [String]
    public let infoPlistValues: [String: String]
    public let profileEntitlements: [String: String]
    public let profileAppGroups: [String]
    public let profileDeviceCount: Int
    public let profileExpirationDate: Date?
    public let appIconPath: String?
    public let appIconData: Data?
    public let sizeBreakdown: IPAArchiveSizeBreakdown

    public init(
        fileName: String,
        bundleIdentifier: String,
        displayName: String,
        version: String,
        minimumOSVersion: String?,
        supportedDevices: [String],
        urlSchemes: [String],
        extensionBundleIdentifiers: [String],
        architectures: [String],
        buildMetadata: [MachOBuildMetadata],
        encryptedSliceCount: Int,
        linkedLibraries: [String],
        infoPlistValues: [String: String],
        profileEntitlements: [String: String],
        profileAppGroups: [String],
        profileDeviceCount: Int,
        profileExpirationDate: Date?,
        appIconPath: String? = nil,
        appIconData: Data? = nil,
        sizeBreakdown: IPAArchiveSizeBreakdown
    ) {
        self.fileName = fileName
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.minimumOSVersion = minimumOSVersion
        self.supportedDevices = supportedDevices
        self.urlSchemes = urlSchemes
        self.extensionBundleIdentifiers = extensionBundleIdentifiers
        self.architectures = architectures
        self.buildMetadata = buildMetadata
        self.encryptedSliceCount = encryptedSliceCount
        self.linkedLibraries = linkedLibraries
        self.infoPlistValues = infoPlistValues
        self.profileEntitlements = profileEntitlements
        self.profileAppGroups = profileAppGroups
        self.profileDeviceCount = profileDeviceCount
        self.profileExpirationDate = profileExpirationDate
        self.appIconPath = appIconPath
        self.appIconData = appIconData
        self.sizeBreakdown = sizeBreakdown
    }
}

/// Added, removed, or modified metadata between two inspected archives.
public struct IPAStudioChange: Codable, Equatable, Sendable, Identifiable {
    public enum Category: String, Codable, Sendable {
        case infoPlist
        case entitlement
        case linkedLibrary
        case extensionBundle
        case appIcon
    }

    public enum Kind: String, Codable, Sendable {
        case added
        case removed
        case modified
    }

    public let category: Category
    public let kind: Kind
    public let key: String
    public let oldValue: String?
    public let newValue: String?

    public var id: String { "\(category.rawValue):\(key):\(kind.rawValue)" }

    public init(category: Category, kind: Kind, key: String, oldValue: String?, newValue: String?) {
        self.category = category
        self.kind = kind
        self.key = key
        self.oldValue = oldValue
        self.newValue = newValue
    }
}

/// Comparable results for the IPA comparison workbench.
public struct IPAStudioDiffReport: Codable, Equatable, Sendable {
    public let changes: [IPAStudioChange]
    public let archiveSizeDelta: Int64

    public init(changes: [IPAStudioChange], archiveSizeDelta: Int64) {
        self.changes = changes
        self.archiveSizeDelta = archiveSizeDelta
    }
}

/// Analyzes safe IPA metadata, executable commands, embedded profiles, and archive size.
public struct IPAStudioAnalyzer: Sendable {
    public enum AnalysisError: LocalizedError, Equatable, Sendable {
        case invalidArchive
        case missingInfoPlist
        case invalidInfoPlist

        public var errorDescription: String? {
            switch self {
            case .invalidArchive: "The selected file is not a valid application archive."
            case .missingInfoPlist: "The application archive is missing its Info.plist."
            case .invalidInfoPlist: "The application Info.plist could not be decoded."
            }
        }
    }

    private static let maximumArchiveBytes = 512 * 1_024 * 1_024
    private static let maximumExpandedBytes: Int64 = 2 * 1_024 * 1_024 * 1_024

    public init() {}

    public func analyze(data: Data, fileName: String = "Application.ipa") throws -> IPAStudioReport {
        guard data.count <= Self.maximumArchiveBytes else { throw SignedArchiveAuditor.AuditError.archiveTooLarge }
        let audit = try SignedArchiveAuditor().audit(data: data, includeMainExecutable: true)
        guard let executableData = audit.mainExecutableData else { throw AnalysisError.invalidArchive }
        let entries = try ZipArchiveService.readEntries(
            from: data,
            maximumUncompressedBytes: Self.maximumExpandedBytes
        )
        try validateEntryPaths(entries)

        let root = Self.normalize(audit.appBundlePath)
        let infoPath = "\(root)/Info.plist"
        guard let infoEntry = entries.first(where: { Self.normalize($0.path) == infoPath }) else {
            throw AnalysisError.missingInfoPlist
        }
        guard let info = try? PropertyListSerialization.propertyList(
            from: infoEntry.data,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw AnalysisError.invalidInfoPlist
        }

        let dependencyReport = try TweakDependencyInspector().inspect(machOData: executableData)
        let fairPlay = try FairPlayInspector().inspect(data: executableData)
        let buildMetadata = try TweakDependencyInspector().inspectBuildMetadata(machOData: executableData)
        let profile = embeddedProfile(entries: entries, appRoot: root)
        let extensions = extensionIdentifiers(entries: entries, appRoot: root)
        let icon = appIcon(entries: entries, appRoot: root, info: info)
        let executablePath = "\(root)/\(audit.executablePath.split(separator: "/").last.map(String.init) ?? "")"
        let sizes = IPAArchiveSizeBreakdown.measure(
            entries: entries,
            appBundlePath: root,
            executablePath: executablePath,
            ipaBytes: Int64(data.count)
        )

        return IPAStudioReport(
            fileName: fileName,
            bundleIdentifier: audit.bundleIdentifier,
            displayName: info["CFBundleDisplayName"] as? String
                ?? info["CFBundleName"] as? String
                ?? audit.displayName,
            version: info["CFBundleShortVersionString"] as? String ?? audit.version,
            minimumOSVersion: info["MinimumOSVersion"] as? String,
            supportedDevices: (info["UISupportedDevices"] as? [String] ?? []).sorted(),
            urlSchemes: Self.urlSchemes(from: info),
            extensionBundleIdentifiers: extensions,
            architectures: dependencyReport.architectures,
            buildMetadata: buildMetadata,
            encryptedSliceCount: fairPlay.encryptedCount,
            linkedLibraries: dependencyReport.linkedLibraries,
            infoPlistValues: Self.flatten(info),
            profileEntitlements: profile.entitlements,
            profileAppGroups: profile.appGroups,
            profileDeviceCount: profile.deviceCount,
            profileExpirationDate: profile.expirationDate,
            appIconPath: icon?.path,
            appIconData: icon?.data,
            sizeBreakdown: sizes
        )
    }

    private func validateEntryPaths(_ entries: [ZipArchiveService.Entry]) throws {
        for entry in entries {
            let path = entry.path.replacingOccurrences(of: "\\", with: "/")
            guard !path.hasPrefix("/"),
                  !path.split(separator: "/").contains(".."),
                  !path.contains("\0") else {
                throw AnalysisError.invalidArchive
            }
        }
    }

    private struct EmbeddedProfile: Sendable {
        let entitlements: [String: String]
        let appGroups: [String]
        let deviceCount: Int
        let expirationDate: Date?
    }

    private func embeddedProfile(entries: [ZipArchiveService.Entry], appRoot: String) -> EmbeddedProfile {
        let profilePath = "\(appRoot)/embedded.mobileprovision"
        guard let entry = entries.first(where: { Self.normalize($0.path) == profilePath }),
              let profile = try? MobileProvisionParser.propertyList(from: entry.data) else {
            return EmbeddedProfile(entitlements: [:], appGroups: [], deviceCount: 0, expirationDate: nil)
        }
        let entitlements = profile["Entitlements"] as? [String: Any] ?? [:]
        return EmbeddedProfile(
            entitlements: Self.flatten(entitlements),
            appGroups: (entitlements["com.apple.security.application-groups"] as? [String] ?? []).sorted(),
            deviceCount: (profile["ProvisionedDevices"] as? [String] ?? []).count,
            expirationDate: profile["ExpirationDate"] as? Date
        )
    }

    private func appIcon(
        entries: [ZipArchiveService.Entry],
        appRoot: String,
        info: [String: Any]
    ) -> (path: String, data: Data)? {
        let iconDictionaries = ["CFBundleIcons", "CFBundleIcons~ipad"].compactMap {
            info[$0] as? [String: Any]
        }
        let primaryIconNames = iconDictionaries.compactMap {
            $0["CFBundlePrimaryIcon"] as? [String: Any]
        }.flatMap { $0["CFBundleIconFiles"] as? [String] ?? [] }
        let declaredNames = (info["CFBundleIconFiles"] as? [String] ?? []) + primaryIconNames

        for declaredName in declaredNames {
            guard !declaredName.contains("/"), !declaredName.contains("\\"),
                  declaredName != ".", declaredName != ".." else {
                continue
            }
            let baseName = declaredName.lowercased().hasSuffix(".png")
                ? String(declaredName.dropLast(4))
                : declaredName
            let candidates = ["@3x", "@2x", ""].map { "\(baseName)\($0).png" }
            for candidate in candidates {
                let path = "\(appRoot)/\(candidate)"
                if let entry = entries.first(where: {
                    Self.normalize($0.path) == path && $0.data.count <= 16 * 1_024 * 1_024
                }) {
                    return (entry.path, entry.data)
                }
            }
        }
        return nil
    }

    private func extensionIdentifiers(entries: [ZipArchiveService.Entry], appRoot: String) -> [String] {
        let prefix = "\(appRoot)/plugins/"
        return entries.compactMap { entry in
            let path = Self.normalize(entry.path)
            guard path.hasPrefix(prefix), path.hasSuffix(".appex/info.plist"),
                  let plist = try? PropertyListSerialization.propertyList(
                      from: entry.data,
                      options: [],
                      format: nil
                  ) as? [String: Any],
                  let identifier = plist["CFBundleIdentifier"] as? String else {
                return nil
            }
            return identifier
        }.sorted()
    }

    private static func urlSchemes(from info: [String: Any]) -> [String] {
        let types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        return Array(Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] })).sorted()
    }

    private static func flatten(_ dictionary: [String: Any]) -> [String: String] {
        var result: [String: String] = [:]
        flatten(dictionary, prefix: "", into: &result)
        return result
    }

    private static func flatten(_ value: Any, prefix: String, into result: inout [String: String]) {
        if let dictionary = value as? [String: Any] {
            for key in dictionary.keys.sorted() {
                flatten(dictionary[key] as Any, prefix: prefix.isEmpty ? key : "\(prefix).\(key)", into: &result)
            }
        } else if let values = value as? [Any] {
            for (index, item) in values.enumerated() {
                flatten(item, prefix: "\(prefix)[\(index)]", into: &result)
            }
        } else if let string = value as? String {
            result[prefix] = string
        } else if let date = value as? Date {
            result[prefix] = ISO8601DateFormatter().string(from: date)
        } else if value is Data {
            result[prefix] = "<binary>"
        } else if let number = value as? NSNumber {
            result[prefix] = number.stringValue
        }
    }

    private static func normalize(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
    }
}

/// Produces stable key/value changes between two reports.
public enum IPAStudioDiffer {
    public static func compare(_ before: IPAStudioReport, _ after: IPAStudioReport) -> IPAStudioDiffReport {
        var changes: [IPAStudioChange] = []
        appendDictionaryChanges(
            category: .infoPlist,
            before: before.infoPlistValues,
            after: after.infoPlistValues,
            into: &changes
        )
        appendDictionaryChanges(
            category: .entitlement,
            before: before.profileEntitlements,
            after: after.profileEntitlements,
            into: &changes
        )
        appendSetChanges(
            category: .linkedLibrary,
            before: Set(before.linkedLibraries),
            after: Set(after.linkedLibraries),
            into: &changes
        )
        appendSetChanges(
            category: .extensionBundle,
            before: Set(before.extensionBundleIdentifiers),
            after: Set(after.extensionBundleIdentifiers),
            into: &changes
        )
        if before.appIconData != after.appIconData {
            changes.append(IPAStudioChange(
                category: .appIcon,
                kind: changeKind(
                    oldValue: before.appIconData == nil ? nil : "image",
                    newValue: after.appIconData == nil ? nil : "image"
                ),
                key: "application-icon",
                oldValue: before.appIconPath,
                newValue: after.appIconPath
            ))
        }
        return IPAStudioDiffReport(
            changes: changes.sorted { lhs, rhs in
                if lhs.category.rawValue != rhs.category.rawValue {
                    return lhs.category.rawValue < rhs.category.rawValue
                }
                if lhs.key != rhs.key { return lhs.key < rhs.key }
                return lhs.kind.rawValue < rhs.kind.rawValue
            },
            archiveSizeDelta: sizeDelta(
                before: before.sizeBreakdown.ipaBytes,
                after: after.sizeBreakdown.ipaBytes
            )
        )
    }

    private static func appendDictionaryChanges(
        category: IPAStudioChange.Category,
        before: [String: String],
        after: [String: String],
        into changes: inout [IPAStudioChange]
    ) {
        for key in Set(before.keys).union(after.keys).sorted() {
            let oldValue = before[key]
            let newValue = after[key]
            guard oldValue != newValue else { continue }
            changes.append(IPAStudioChange(
                category: category,
                kind: changeKind(oldValue: oldValue, newValue: newValue),
                key: key,
                oldValue: oldValue,
                newValue: newValue
            ))
        }
    }

    private static func appendSetChanges(
        category: IPAStudioChange.Category,
        before: Set<String>,
        after: Set<String>,
        into changes: inout [IPAStudioChange]
    ) {
        for item in before.subtracting(after).sorted() {
            changes.append(IPAStudioChange(
                category: category,
                kind: .removed,
                key: item,
                oldValue: item,
                newValue: nil
            ))
        }
        for item in after.subtracting(before).sorted() {
            changes.append(IPAStudioChange(
                category: category,
                kind: .added,
                key: item,
                oldValue: nil,
                newValue: item
            ))
        }
    }

    private static func sizeDelta(before: Int64, after: Int64) -> Int64 {
        let (delta, overflow) = after.subtractingReportingOverflow(before)
        guard overflow else { return delta }
        return after >= 0 && before < 0 ? Int64.max : Int64.min
    }

    private static func changeKind(oldValue: String?, newValue: String?) -> IPAStudioChange.Kind {
        if oldValue == nil { return .added }
        if newValue == nil { return .removed }
        return .modified
    }
}
