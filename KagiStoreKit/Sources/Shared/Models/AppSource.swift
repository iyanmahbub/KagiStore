//
//  AppSource.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A news or release-story entry published alongside a source's apps.
public struct SourceNewsItem: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let caption: String?
    public let date: Date?
    /// The bundle identifier this story belongs to, when it is app-specific.
    public let appIdentifier: String?
    /// A page to open for the full story.
    public let url: URL?

    public init(
        id: String, title: String, caption: String? = nil,
        date: Date? = nil, appIdentifier: String? = nil,
        url: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.caption = caption
        self.date = date
        self.appIdentifier = appIdentifier
        self.url = url
    }

    private enum CodingKeys: String, CodingKey {
        case id, identifier, title, caption, date, url
        case appIdentifier = "app"
        case appID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let title = try container.decode(String.self, forKey: .title)
        let date = try container.decodeIfPresent(Date.self, forKey: .date)
        // Feeds rarely give news a stable id; derive one from the content.
        self.id =
            try container.decodeIfPresent(String.self, forKey: .id)
            ?? container.decodeIfPresent(String.self, forKey: .identifier)
            ?? "\(title)-\(date?.timeIntervalSince1970 ?? 0)"
        self.title = title
        self.caption = try container.decodeIfPresent(String.self, forKey: .caption)
        self.date = date
        self.appIdentifier =
            try container.decodeIfPresent(String.self, forKey: .appIdentifier)
            ?? container.decodeIfPresent(String.self, forKey: .appID)
        if let raw = try container.decodeIfPresent(String.self, forKey: .url) {
            self.url = URL(string: raw)
        } else {
            self.url = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(caption, forKey: .caption)
        try container.encodeIfPresent(date, forKey: .date)
        try container.encodeIfPresent(appIdentifier, forKey: .appIdentifier)
        try container.encodeIfPresent(url?.absoluteString, forKey: .url)
    }
}

/// One source feed: where it came from and everything it publishes.
public struct AppSource: Codable, Identifiable, Hashable, Sendable {
    /// Canonical identity of the source — its feed URL.
    public let id: URL
    public let name: String
    /// A reverse-DNS identifier the feed declares for itself.
    public let identifier: String?
    public let sourceDescription: String?
    public let iconURL: URL?
    public let apps: [StoreApp]
    public let news: [SourceNewsItem]

    public init(
        id: URL, name: String, identifier: String? = nil,
        sourceDescription: String? = nil, iconURL: URL? = nil,
        apps: [StoreApp] = [], news: [SourceNewsItem] = []
    ) {
        self.id = id
        self.name = name
        self.identifier = identifier
        self.sourceDescription = sourceDescription
        self.iconURL = iconURL
        self.apps = apps
        self.news = news
    }

    /// Number of apps the feed currently publishes.
    public var appCount: Int { apps.count }

    /// Looks up an app by bundle identifier.
    public func app(withBundleIdentifier identifier: String) -> StoreApp? {
        apps.first { $0.bundleIdentifier == identifier }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, identifier, apps, news
        case sourceDescription = "description"
        case iconURL
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try container.decodeIfPresent(String.self, forKey: .id)
        guard let id = rawID.flatMap(URL.init(string:)) else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: container.codingPath,
                    debugDescription: "Source feed is missing its own URL (id)"))
        }
        self.id = id
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? id.host ?? "Source"
        self.identifier = try container.decodeIfPresent(String.self, forKey: .identifier)
        self.sourceDescription = try container.decodeIfPresent(String.self, forKey: .sourceDescription)
        if let rawIcon = try container.decodeIfPresent(String.self, forKey: .iconURL) {
            self.iconURL = URL(string: rawIcon)
        } else {
            self.iconURL = nil
        }
        // A malformed app record should not hide every valid app in the
        // same publisher feed. Keep the array shape strict, but isolate each
        // element's decoding failure.
        let appRecords = try container.decodeIfPresent([Lenient<StoreApp>].self, forKey: .apps) ?? []
        self.apps = appRecords.compactMap(\.value)
        self.news = try container.decodeIfPresent([SourceNewsItem].self, forKey: .news) ?? []
    }

    private struct Lenient<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }
}

/// A source the user has added, plus its state in the local catalog.
public struct SourceRecord: Codable, Identifiable, Hashable, Sendable {
    public enum Origin: String, Codable, Hashable, Sendable {
        case builtIn
        case discovered
        case imported
        case userAdded
    }

    public var id: URL { feedURL }
    /// Where the feed is fetched from.
    public let feedURL: URL
    /// Display name; defaults to the host until the feed is first fetched.
    public var displayName: String
    /// True when the user explicitly chose a display name.
    public var hasCustomDisplayName: Bool
    /// Whether the source participates in catalog merging.
    public var isEnabled: Bool
    /// Sort position among enabled sources; lower sorts first.
    public var sortOrder: Int
    /// Last successful fetch, used for cache headers and the UI.
    public var lastRefreshed: Date?
    /// Last fetch attempt — success or failure — so the list can show
    /// when a source was last checked even while it is failing.
    public var lastChecked: Date?
    /// Last fetch failure, cleared on success.
    public var lastError: String?
    /// Consecutive failed refreshes; reset to zero on success.
    public var failureStreak: Int
    /// Version delta recorded by the last successful refresh, or
    /// `nil` when no previous baseline existed to compare against.
    public var lastChange: SourceChangeSummary?
    /// Pinned to the top of the source list; favorites sort first.
    public var isFavorite: Bool
    /// Whether stories from this feed appear in the aggregated news surface.
    public var showsNews: Bool
    /// Where this record entered the catalog; old records migrate as user-added.
    public var origin: Origin
    /// Discovery provider and publisher URL are informational provenance only.
    public var discoveryProvider: String?
    public var discoveryReference: URL?

    public init(
        feedURL: URL, displayName: String? = nil, hasCustomDisplayName: Bool? = nil,
        isEnabled: Bool = true, sortOrder: Int = 0, lastRefreshed: Date? = nil,
        lastChecked: Date? = nil, lastError: String? = nil,
        failureStreak: Int = 0, lastChange: SourceChangeSummary? = nil,
        isFavorite: Bool = false, showsNews: Bool = true, origin: Origin = .userAdded,
        discoveryProvider: String? = nil, discoveryReference: URL? = nil
    ) {
        self.feedURL = feedURL
        self.displayName = displayName ?? feedURL.host ?? feedURL.absoluteString
        self.hasCustomDisplayName = hasCustomDisplayName ?? (displayName != nil)
        self.isEnabled = isEnabled
        self.sortOrder = sortOrder
        self.lastRefreshed = lastRefreshed
        self.lastChecked = lastChecked
        self.lastError = lastError
        self.failureStreak = failureStreak
        self.lastChange = lastChange
        self.isFavorite = isFavorite
        self.showsNews = showsNews
        self.origin = origin
        self.discoveryProvider = discoveryProvider
        self.discoveryReference = discoveryReference
    }

    private enum CodingKeys: String, CodingKey {
        case feedURL, displayName, hasCustomDisplayName, isEnabled, sortOrder,
            lastRefreshed, lastChecked, lastError, failureStreak, lastChange, isFavorite,
            showsNews, origin, discoveryProvider, discoveryReference
    }

    /// Reads records saved before the provenance fields existed.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        feedURL = try container.decode(URL.self, forKey: .feedURL)
        let decodedDisplayName =
            try container.decodeIfPresent(String.self, forKey: .displayName)
            ?? feedURL.host ?? feedURL.absoluteString
        displayName = decodedDisplayName
        // The remote schema persisted user-renamed display names but did not
        // persist a custom-name flag. Preserve those names during migration;
        // when the stored value is just the URL host, it remains feed-managed.
        // A legacy feed-provided name that differs from its host is ambiguous,
        // so prefer preserving the user's visible value over silently replacing it.
        hasCustomDisplayName =
            try container.decodeIfPresent(Bool.self, forKey: .hasCustomDisplayName)
            ?? (decodedDisplayName != (feedURL.host ?? feedURL.absoluteString))
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        sortOrder = try container.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        lastRefreshed = try container.decodeIfPresent(Date.self, forKey: .lastRefreshed)
        lastChecked = try container.decodeIfPresent(Date.self, forKey: .lastChecked)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        failureStreak = try container.decodeIfPresent(Int.self, forKey: .failureStreak) ?? 0
        lastChange = try container.decodeIfPresent(
            SourceChangeSummary.self,
            forKey: .lastChange)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        showsNews = try container.decodeIfPresent(Bool.self, forKey: .showsNews) ?? true
        origin = try container.decodeIfPresent(Origin.self, forKey: .origin) ?? .userAdded
        discoveryProvider = try container.decodeIfPresent(String.self, forKey: .discoveryProvider)
        discoveryReference = try container.decodeIfPresent(URL.self, forKey: .discoveryReference)
    }
}
