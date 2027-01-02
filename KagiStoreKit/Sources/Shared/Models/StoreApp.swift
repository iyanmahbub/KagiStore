//
//  StoreApp.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A broad category used for grouping and filtering in Discover.
public enum AppCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case games
    case entertainment
    case utilities
    case productivity
    case development
    case social
    case media
    case customization
    case education
    case other

    public var displayName: String {
        switch self {
        case .games: return "Games"
        case .entertainment: return "Entertainment"
        case .utilities: return "Utilities"
        case .productivity: return "Productivity"
        case .development: return "Development"
        case .social: return "Social"
        case .media: return "Media"
        case .customization: return "Customization"
        case .education: return "Education"
        case .other: return "Other"
        }
    }

    /// Matches the stable English label and the app's localized category name.
    /// The package does not own localization resources; the host bundle supplies
    /// translations when available, with the stable label as a fallback.
    public func matchesSearchTerm(_ term: String) -> Bool {
        if displayName.localizedCaseInsensitiveContains(term) { return true }
        let localized = Bundle.main.localizedString(forKey: displayName, value: displayName, table: nil)
        return localized != displayName && localized.localizedCaseInsensitiveContains(term)
    }

    /// Maps the loose category strings feeds use onto the known set.
    public init(normalizing raw: String) {
        switch raw.lowercased() {
        case "game", "games", "gaming", "emulator", "emulators", "arcade",
            "action", "rpg", "adventure", "puzzle", "racing", "sports",
            "strategy", "simulation", "casual", "board games", "retro":
            self = .games
        case "entertainment", "fun":
            self = .entertainment
        case "utilities", "utility", "tools":
            self = .utilities
        case "productivity", "business":
            self = .productivity
        case "development", "developer", "developer tools":
            self = .development
        case "social", "social networking":
            self = .social
        case "media", "photo & video", "music", "video":
            self = .media
        case "customization", "tweaks", "customization & hacks":
            self = .customization
        case "education", "reference":
            self = .education
        default:
            self = .other
        }
    }
}

/// An app entry as published by a source feed.
///
/// The bundle identifier is the identity of an app everywhere in KagiStore:
/// catalog deduplication, library lookups, and update checks all key on it.
public struct StoreApp: Codable, Identifiable, Hashable, Sendable {
    /// The bundle identifier, for example `com.example.player`.
    public let bundleIdentifier: String
    public let name: String
    /// One-line subtitle shown under the name.
    public let subtitle: String?
    /// Long-form description shown on the detail page.
    public let appDescription: String?
    public let developerName: String?
    public let iconURL: URL?
    /// Screenshot URLs explicitly published by the source feed, in feed order.
    public let screenshots: [URL]
    public let category: AppCategory
    /// Every build the feed publishes for this app, newest first when known.
    public let versions: [AppVersion]
    /// URL of the app's human-readable page, when the feed provides one.
    public let websiteURL: URL?
    /// True when the feed marks the entry as featured; feeds that do not
    /// say leave this unset.
    public let featured: Bool?

    public var id: String { bundleIdentifier }

    public init(
        bundleIdentifier: String, name: String,
        subtitle: String? = nil, appDescription: String? = nil,
        developerName: String? = nil, iconURL: URL? = nil,
        screenshots: [URL] = [], category: AppCategory = .other,
        versions: [AppVersion], websiteURL: URL? = nil,
        featured: Bool? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.subtitle = subtitle
        self.appDescription = appDescription
        self.developerName = developerName
        self.iconURL = iconURL
        self.screenshots = Self.validImageURLs(screenshots)
        self.category = category
        self.versions = versions
        self.websiteURL = websiteURL
        self.featured = featured
    }

    /// The newest build the feed publishes.
    public var latestVersion: AppVersion? {
        versions.filter { $0.parsedVersion.isValid }.max { lhs, rhs in
            if lhs.parsedVersion != rhs.parsedVersion {
                return lhs.parsedVersion < rhs.parsedVersion
            }
            if lhs.channel != rhs.channel {
                return lhs.channel != nil
            }
            return (lhs.date ?? .distantPast) < (rhs.date ?? .distantPast)
        }
    }

    /// Builds newer than `version`, for update checks.
    public func versions(newerThan version: VersionNumber) -> [AppVersion] {
        guard version.isValid else { return [] }
        return versions.filter { $0.parsedVersion.isValid && $0.parsedVersion > version }
    }

    /// True when a build newer than `version` exists in this entry.
    public func hasUpdate(since version: VersionNumber) -> Bool {
        version.isValid
            && versions.contains {
                $0.parsedVersion.isValid && $0.parsedVersion > version
            }
    }
}

extension StoreApp {
    private enum CodingKeys: String, CodingKey {
        case bundleIdentifier
        case identifier
        case bundleID
        case id
        case name
        case subtitle
        case appDescription = "description"
        case developerName
        case iconURL
        case screenshotURLs
        case screenshots
        case category
        case versions
        case releaseChannels
        case websiteURL
        case featured
        // Flat dialect fields: the current build sits on the app itself.
        case version
        case downloadURL
        case size
        case sha256
        case versionDate
        case versionDescription
        case minOSVersion
    }

    private struct ReleaseChannel: Decodable {
        let track: String
        let releases: [AppVersion]

        private enum CodingKeys: String, CodingKey {
            case track
            case releases
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            track = try container.decodeIfPresent(String.self, forKey: .track) ?? ""
            releases = try container.decodeIfPresent([AppVersion].self, forKey: .releases) ?? []
        }
    }

    private struct ScreenshotReference: Decodable {
        let url: URL?

        private enum CodingKeys: String, CodingKey {
            case url, imageURL
        }

        init(from decoder: Decoder) throws {
            if let value = try? decoder.singleValueContainer().decode(String.self) {
                url = URL(string: value)
                return
            }
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let raw =
                try values.decodeIfPresent(String.self, forKey: .url)
                ?? values.decodeIfPresent(String.self, forKey: .imageURL)
            url = raw.flatMap(URL.init(string:))
        }
    }

    private static func validImageURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<URL>()
        return urls.filter { url in
            guard let scheme = url.scheme?.lowercased(),
                ["http", "https"].contains(scheme),
                url.host != nil, url.user == nil, url.password == nil
            else { return false }
            return seen.insert(url).inserted
        }
    }

    private static func applying(channel: String?, to version: AppVersion) -> AppVersion {
        AppVersion(
            versionString: version.versionString,
            date: version.date,
            localizedDescription: version.localizedDescription,
            links: version.links,
            minOSVersion: version.minOSVersion,
            maxOSVersion: version.maxOSVersion,
            channel: channel)
    }

    private static func sharesDownload(_ lhs: AppVersion, with rhs: AppVersion) -> Bool {
        lhs.links.contains { left in
            rhs.links.contains { right in
                left.platform == right.platform && left.url.absoluteString == right.url.absoluteString
            }
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // `bundleIdentifier` is canonical; `identifier`, `bundleID`, and `id`
        // appear in other feed dialects and are accepted as aliases.
        guard
            let identifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
                ?? container.decodeIfPresent(String.self, forKey: .identifier)
                ?? container.decodeIfPresent(String.self, forKey: .bundleID)
                ?? container.decodeIfPresent(String.self, forKey: .id)
        else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: container.codingPath,
                    debugDescription: "Feed entry is missing bundleIdentifier"))
        }
        self.bundleIdentifier = identifier
        self.name = try container.decode(String.self, forKey: .name)
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        self.appDescription = try container.decodeIfPresent(String.self, forKey: .appDescription)
        self.developerName = try container.decodeIfPresent(String.self, forKey: .developerName)
        if let rawIcon = try container.decodeIfPresent(String.self, forKey: .iconURL) {
            self.iconURL = URL(string: rawIcon)
        } else {
            self.iconURL = nil
        }
        let screenshotValues =
            (try? container.decode([ScreenshotReference].self, forKey: .screenshotURLs))
            ?? (try? container.decode([ScreenshotReference].self, forKey: .screenshots))
            ?? []
        self.screenshots = Self.validImageURLs(screenshotValues.compactMap(\.url))
        if let rawCategory = try container.decodeIfPresent(String.self, forKey: .category) {
            self.category = AppCategory(normalizing: rawCategory)
        } else {
            self.category = .other
        }

        var decoded = try container.decodeIfPresent([AppVersion].self, forKey: .versions) ?? []
        let releaseChannels = (try? container.decode([ReleaseChannel].self, forKey: .releaseChannels)) ?? []
        for stableRelease
            in releaseChannels
            .filter({ $0.track.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "stable" })
            .flatMap(\.releases)
        {
            let stableVersion = Self.applying(channel: nil, to: stableRelease)
            if !decoded.contains(where: {
                $0.versionString == stableVersion.versionString && $0.channel == nil
                    && Self.sharesDownload($0, with: stableVersion)
            }) {
                decoded.append(stableVersion)
            }
        }
        // The flat dialect carries the current build directly on the app:
        // `version` + `downloadURL` (+ size / sha256 / dates).
        if let flatVersion = try container.decodeIfPresent(String.self, forKey: .version),
            !flatVersion.isEmpty,
            let rawURL = try container.decodeIfPresent(String.self, forKey: .downloadURL),
            let url = URL(string: rawURL)
        {
            let flat = AppVersion(
                versionString: flatVersion,
                date: try container.decodeIfPresent(Date.self, forKey: .versionDate),
                localizedDescription: try container.decodeIfPresent(
                    String.self, forKey: .versionDescription),
                links: [
                    AppDownloadLink(
                        url: url,
                        size: try container.decodeIfPresent(Int64.self, forKey: .size),
                        checksum: try container.decodeIfPresent(String.self, forKey: .sha256))
                ],
                minOSVersion: try container.decodeIfPresent(String.self, forKey: .minOSVersion))
            if let existing = decoded.firstIndex(where: {
                $0.versionString == flat.versionString && $0.channel == nil
            }) {
                decoded[existing] = flat
            } else {
                decoded.insert(flat, at: 0)
            }
        }
        for releaseChannel in releaseChannels {
            let track = releaseChannel.track.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard track != "stable", !track.isEmpty else { continue }

            for release in releaseChannel.releases {
                let trackedVersion = Self.applying(channel: track, to: release)
                guard
                    !decoded.contains(where: {
                        $0.versionString == trackedVersion.versionString
                            && $0.channel == track
                            && Self.sharesDownload($0, with: trackedVersion)
                    })
                else { continue }
                if let duplicate = decoded.firstIndex(where: {
                    $0.channel == nil && Self.sharesDownload($0, with: trackedVersion)
                }) {
                    decoded.remove(at: duplicate)
                }
                decoded.append(trackedVersion)
            }
        }
        self.versions = decoded

        if let rawSite = try container.decodeIfPresent(String.self, forKey: .websiteURL) {
            self.websiteURL = URL(string: rawSite)
        } else {
            self.websiteURL = nil
        }
        self.featured = try container.decodeIfPresent(Bool.self, forKey: .featured)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(subtitle, forKey: .subtitle)
        try container.encodeIfPresent(appDescription, forKey: .appDescription)
        try container.encodeIfPresent(developerName, forKey: .developerName)
        try container.encodeIfPresent(iconURL?.absoluteString, forKey: .iconURL)
        if !screenshots.isEmpty {
            try container.encode(screenshots.map(\.absoluteString), forKey: .screenshotURLs)
        }
        try container.encode(category, forKey: .category)
        try container.encode(versions, forKey: .versions)
        try container.encodeIfPresent(websiteURL?.absoluteString, forKey: .websiteURL)
        try container.encodeIfPresent(featured, forKey: .featured)
    }
}
