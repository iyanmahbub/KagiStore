import Foundation

/// A broad category used for grouping and filtering in Discover.
public enum AppCategory: String, Codable, CaseIterable, Sendable {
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

    /// Maps the loose category strings feeds use onto the known set.
    public init(normalizing raw: String) {
        switch raw.lowercased() {
        case "game", "games", "gaming":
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
    public let category: AppCategory
    /// Every build the feed publishes for this app, newest first when known.
    public let versions: [AppVersion]
    /// URL of the app's human-readable page, when the feed provides one.
    public let websiteURL: URL?

    public var id: String { bundleIdentifier }

    public init(bundleIdentifier: String, name: String,
                subtitle: String? = nil, appDescription: String? = nil,
                developerName: String? = nil, iconURL: URL? = nil,
                category: AppCategory = .other,
                versions: [AppVersion], websiteURL: URL? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.subtitle = subtitle
        self.appDescription = appDescription
        self.developerName = developerName
        self.iconURL = iconURL
        self.category = category
        self.versions = versions
        self.websiteURL = websiteURL
    }

    /// The newest build the feed publishes.
    public var latestVersion: AppVersion? {
        versions.max { $0.parsedVersion < $1.parsedVersion }
    }

    /// Builds newer than `version`, for update checks.
    public func versions(newerThan version: VersionNumber) -> [AppVersion] {
        versions.filter { $0.parsedVersion > version }
    }

    /// True when a build newer than `version` exists in this entry.
    public func hasUpdate(since version: VersionNumber) -> Bool {
        versions.contains { $0.parsedVersion > version }
    }
}

extension StoreApp: Decodable {
    private enum CodingKeys: String, CodingKey {
        case bundleIdentifier
        case identifier
        case bundleID
        case name
        case subtitle
        case appDescription = "description"
        case developerName
        case iconURL
        case category
        case versions
        case websiteURL
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // `bundleIdentifier` is canonical; `identifier` and `bundleID` appear
        // in older feed dialects and are accepted as aliases.
        guard let identifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
            ?? container.decodeIfPresent(String.self, forKey: .identifier)
            ?? container.decodeIfPresent(String.self, forKey: .bundleID) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: container.codingPath,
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
        if let rawCategory = try container.decodeIfPresent(String.self, forKey: .category) {
            self.category = AppCategory(normalizing: rawCategory)
        } else {
            self.category = .other
        }
        self.versions = try container.decodeIfPresent([AppVersion].self, forKey: .versions) ?? []
        if let rawSite = try container.decodeIfPresent(String.self, forKey: .websiteURL) {
            self.websiteURL = URL(string: rawSite)
        } else {
            self.websiteURL = nil
        }
    }
}
