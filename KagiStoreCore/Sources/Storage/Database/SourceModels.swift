// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// A single update announcement published by a repository.
public struct RepoNewsItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var date: Date?
    public var appBundleIdentifier: String?
    public var appBundleIdentifiers: [String]?
    public var sourceID: UUID
    public var sourceName: String
    public var url: URL?
    public var detail: String?

    public init(id: String,
                title: String,
                date: Date? = nil,
                appBundleIdentifier: String? = nil,
                appBundleIdentifiers: [String]? = nil,
                sourceID: UUID,
                sourceName: String,
                url: URL? = nil,
                detail: String? = nil) {
        self.id = id
        self.title = title
        self.date = date
        self.appBundleIdentifier = appBundleIdentifier
        self.appBundleIdentifiers = appBundleIdentifiers
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.url = url
        self.detail = detail
    }
}

/// Applications sharing a bundle identifier, with one selectable listing per source.
public struct GroupedAppListing: Codable, Identifiable, Hashable, Sendable {
    public var bundleIdentifier: String
    public var apps: [AppPackage]
    public var id: String {
        let sources = Set(apps.compactMap(\.sourceID)).map(\.uuidString).sorted().joined(separator: ",")
        return "\(bundleIdentifier.lowercased())#\(sources)"
    }
    public var sourceCount: Int { Set(apps.compactMap(\.sourceID)).count }
    public var availabilityDescription: String { "Available from \(sourceCount) sources" }
    public var requiresSourceSelection: Bool { sourceCount > 1 }

    public init(bundleIdentifier: String, apps: [AppPackage]) {
        self.bundleIdentifier = bundleIdentifier
        self.apps = apps
    }
}

/// A fully decoded repository feed ready for caching and presentation.
public struct ParsedSourceFeed: Sendable {
    public var source: RepoSource
    public var apps: [AppPackage]
    public var news: [RepoNewsItem]
    public var permissions: [String]

    public init(source: RepoSource, apps: [AppPackage], news: [RepoNewsItem], permissions: [String] = []) {
        self.source = source
        self.apps = apps
        self.news = news
        self.permissions = permissions
    }
}
