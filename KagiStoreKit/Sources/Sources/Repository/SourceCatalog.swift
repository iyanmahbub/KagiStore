//
//  SourceCatalog.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The merged view over every enabled source.
///
/// KagiStore treats sources as independent publishers that may well ship the
/// same app — a store, an emulator, a utility mirrored in three feeds. The
/// catalog merges them into one list keyed by bundle identifier, keeps the
/// newest version each publisher offers, and records where every copy came
/// from so the UI can offer a source choice at install time.
public struct SourceCatalog: Sendable {
    /// One exact source-feed publication of a selected app version and link.
    public struct Publication: Sendable, Identifiable {
        public let source: AppSource
        public let app: StoreApp
        public let version: AppVersion
        public let link: AppDownloadLink
        /// Disambiguates repeated app/version records inside the same feed.
        public let recordDiscriminator: String
        public var recordLabel: String {
            let parts = recordDiscriminator.split(separator: ".")
            guard parts.count >= 3,
                let appIndex = Int(parts[1]), let versionIndex = Int(parts[2])
            else { return "publisher metadata" }
            let linkLabel: String
            if parts.count >= 4, let linkIndex = Int(parts[3]) {
                linkLabel = " · link \(linkIndex + 1)"
            } else {
                linkLabel = ""
            }
            return "app record \(appIndex + 1) · release record \(versionIndex + 1)\(linkLabel)"
        }

        /// Stable per-publication identity without embedding a signed download URL.
        public var id: String {
            "\(source.id.absoluteString)|\(app.bundleIdentifier)|\(version.versionString)|\(version.channel ?? "stable")|\(linkID)|\(recordDiscriminator)"
        }

        /// Stable provenance identity. Prefer the publisher's artifact digest;
        /// otherwise hash canonical URL metadata without query/fragment values.
        public var linkID: String {
            if let checksum = link.checksum?.lowercased(), !checksum.isEmpty {
                return "sha256:\(checksum)"
            }
            let host = link.url.host?.lowercased() ?? ""
            let port = link.url.port.map { ":\($0)" } ?? ""
            let size = link.size.map { String($0) } ?? "unknown"
            let canonical = "\(host)\(port)\(link.url.path)|\(link.platform.rawValue)|\(size)"
            return "metadata:\(SHA256.hash(canonical).hexEncodedString)"
        }
    }

    /// One app as seen across all sources.
    public struct Entry: Sendable {
        /// The app with its versions merged from every source.
        public let app: StoreApp
        /// Sources that publish this app, in catalog order.
        public let sources: [URL]
        /// The newest version available anywhere.
        public let newestVersion: AppVersion?

        public init(app: StoreApp, sources: [URL], newestVersion: AppVersion?) {
            self.app = app
            self.sources = sources
            self.newestVersion = newestVersion
        }
    }

    /// The parsed sources the catalog was built from, in order.
    public let sources: [AppSource]
    /// Merged entries sorted by display name.
    public let entries: [Entry]
    /// Bundle identifiers mapped to their merged entry index.
    private let index: [String: Int]
    /// Alphabetical category slices built once with the catalog, not during
    /// SwiftUI body evaluation.
    private let entriesByCategory: [AppCategory: [Entry]]
    /// Categories represented by at least one catalog entry, in display order.
    public let availableCategories: [AppCategory]
    /// Storefront shelves built once with the catalog, rather than during view rendering.
    public let editorial: Editorial
    private let editorialByCategory: [AppCategory: Editorial]
    private let orderedNews: [SourceNewsItem]

    public init(sources: [AppSource]) {
        self.init(sources: sources, referenceDate: Date())
    }

    public init(sources: [AppSource], referenceDate: Date) {
        self.sources = sources
        var seenNews = Set<SourceNewsItem>()
        self.orderedNews = sources.flatMap(\.news)
            .filter { seenNews.insert($0).inserted }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }

        var merged: [String: (app: StoreApp, sources: [URL])] = [:]
        var order: [String] = []

        for source in sources {
            for app in source.apps {
                if var existing = merged[app.bundleIdentifier] {
                    existing.app = Self.merge(existing.app, with: app)
                    if !existing.sources.contains(source.id) {
                        existing.sources.append(source.id)
                    }
                    merged[app.bundleIdentifier] = existing
                } else {
                    merged[app.bundleIdentifier] = (app, [source.id])
                    order.append(app.bundleIdentifier)
                }
            }
        }

        var built: [Entry] = []
        var builtIndex: [String: Int] = [:]
        for identifier in order {
            guard let value = merged[identifier] else { continue }
            let newest = value.app.versions.filter { $0.parsedVersion.isValid }.max { lhs, rhs in
                if lhs.parsedVersion != rhs.parsedVersion {
                    return lhs.parsedVersion < rhs.parsedVersion
                }
                if lhs.channel != rhs.channel { return lhs.channel != nil }
                return (lhs.date ?? .distantPast) < (rhs.date ?? .distantPast)
            }
            let entry = Entry(
                app: value.app, sources: value.sources,
                newestVersion: newest)
            builtIndex[identifier] = built.count
            built.append(entry)
        }

        let sortedEntries = built.sorted {
            $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending
        }
        self.entries = sortedEntries

        // Build all stable lookup structures once, away from view rendering.
        var sortedIndex: [String: Int] = [:]
        var categoryEntries: [AppCategory: [Entry]] = [:]
        for (position, entry) in sortedEntries.enumerated() {
            sortedIndex[entry.app.bundleIdentifier] = position
            categoryEntries[entry.app.category, default: []].append(entry)
        }
        self.index = sortedIndex
        self.entriesByCategory = categoryEntries
        self.availableCategories = AppCategory.allCases.filter {
            categoryEntries[$0]?.isEmpty == false
        }
        self.editorial = Editorial(entries: sortedEntries, referenceDate: referenceDate)
        self.editorialByCategory = categoryEntries.mapValues {
            Editorial(entries: $0, referenceDate: referenceDate)
        }
    }

    public var appCount: Int { entries.count }

    /// Looks up a merged entry by bundle identifier.
    public func entry(bundleIdentifier: String) -> Entry? {
        guard let position = index[bundleIdentifier] else { return nil }
        return entries[position]
    }

    /// Case-insensitive search over names, subtitles, developers, categories,
    /// and bundle identifiers.
    public func search(_ query: String) -> [Entry] {
        search(query, category: nil)
    }

    /// Searches a pre-indexed category slice when one is selected, preserving
    /// the catalog's stable alphabetical order and avoiding a second filter
    /// pass in view code.
    public func search(_ query: String, category: AppCategory?) -> [Entry] {
        let candidates = category.map { entries(category: $0) } ?? entries
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return candidates }
        let matchingCategories = Set(AppCategory.allCases.filter { $0.matchesSearchTerm(needle) })
        return candidates.filter { entry in
            entry.app.name.localizedCaseInsensitiveContains(needle)
                || entry.app.subtitle?.localizedCaseInsensitiveContains(needle) == true
                || entry.app.developerName?.localizedCaseInsensitiveContains(needle) == true
                || entry.app.bundleIdentifier.localizedCaseInsensitiveContains(needle)
                || matchingCategories.contains(entry.app.category)
        }
    }

    /// Entries restricted to one category.
    public func entries(category: AppCategory) -> [Entry] {
        entriesByCategory[category] ?? []
    }

    /// Apps explicitly marked as featured by their publishing feeds.
    public func featuredEntries() -> [Entry] {
        editorial.featured
    }

    /// Prebuilt storefront shelves for a category, including Games.
    public func editorial(category: AppCategory) -> Editorial {
        editorialByCategory[category] ?? .empty
    }

    /// Related apps ranked by shared category, publisher, and source coverage.
    /// This is deterministic catalog metadata—not personalized tracking—and
    /// always excludes the selected app itself.
    public func relatedEntries(for app: StoreApp, limit: Int = 12) -> [Entry] {
        guard limit > 0 else { return [] }
        let baseSources = Set(entry(bundleIdentifier: app.bundleIdentifier)?.sources ?? [])
        let publisher = app.developerName?.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return entries.compactMap { candidate -> (entry: Entry, score: Int)? in
            guard candidate.app.bundleIdentifier != app.bundleIdentifier else { return nil }
            var score = 0
            if candidate.app.category == app.category { score += 2 }
            if let publisher, !publisher.isEmpty,
                candidate.app.developerName?.trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased() == publisher
            {
                score += 4
            }
            let sharedSourceCount = baseSources.intersection(candidate.sources).count
            score += min(sharedSourceCount, 3)
            guard score > 0 else { return nil }
            return (candidate, score)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.entry.app.name.localizedCaseInsensitiveCompare(rhs.entry.app.name)
                == .orderedAscending
        }
        .prefix(limit)
        .map { $0.entry }
    }

    /// Catalog entries whose newest published version has a date, newest first.
    /// Entries without a release date are omitted instead of inventing a ranking.
    public func recentlyUpdatedEntries(limit: Int = 50) -> [Entry] {
        guard limit > 0 else { return [] }
        return Array(editorial.recent.prefix(limit))
    }

    /// Every distinct news item from every source, newest first. Identical
    /// stories mirrored by feeds are shown once; distinct stories can share an
    /// ID, so callers that render them should key by the complete value.
    public func news() -> [SourceNewsItem] {
        orderedNews
    }

    /// Every distinct download publication for one exact source version.
    /// Source order and then feed link order are stable and deterministic.
    public func publications(bundleIdentifier: String, versionString: String) -> [Publication] {
        sources.enumerated().flatMap { sourcePair -> [Publication] in
            let (sourceIndex, source) = sourcePair
            return source.apps.enumerated().flatMap { appPair -> [Publication] in
                let (appIndex, app) = appPair
                guard app.bundleIdentifier == bundleIdentifier else { return [] }
                return app.versions.enumerated().flatMap { versionPair -> [Publication] in
                    let (versionIndex, version) = versionPair
                    guard version.versionString == versionString else { return [] }
                    var distinctLinks: [(Int, AppDownloadLink)] = []
                    for (linkIndex, link) in version.links.enumerated()
                    where !distinctLinks.contains(where: {
                        Self.samePackageLink($0.1, link)
                    }) {
                        distinctLinks.append((linkIndex, link))
                    }
                    return distinctLinks.map { pair in
                        let (linkIndex, link) = pair
                        return Publication(
                            source: source, app: app, version: version, link: link,
                            recordDiscriminator: "\(sourceIndex).\(appIndex).\(versionIndex).\(linkIndex)")
                    }
                }
            }
        }
    }

    /// Publications for one selected release track. This prevents a stable
    /// build and beta build with the same marketing version from sharing links.
    public func publications(bundleIdentifier: String, version: AppVersion) -> [Publication] {
        sources.enumerated().flatMap { sourcePair -> [Publication] in
            let (sourceIndex, source) = sourcePair
            return source.apps.enumerated().flatMap { appPair -> [Publication] in
                let (appIndex, app) = appPair
                guard app.bundleIdentifier == bundleIdentifier else { return [] }
                return app.versions.enumerated().flatMap { versionPair -> [Publication] in
                    let (versionIndex, publishedVersion) = versionPair
                    guard publishedVersion.versionString == version.versionString,
                        publishedVersion.channel == version.channel
                    else { return [] }
                    var distinctLinks: [(Int, AppDownloadLink)] = []
                    for (linkIndex, link) in publishedVersion.links.enumerated()
                    where !distinctLinks.contains(where: {
                        Self.samePackageLink($0.1, link)
                    }) {
                        distinctLinks.append((linkIndex, link))
                    }
                    return distinctLinks.map { pair in
                        let (linkIndex, link) = pair
                        return Publication(
                            source: source, app: app, version: publishedVersion, link: link,
                            recordDiscriminator: "\(sourceIndex).\(appIndex).\(versionIndex).\(linkIndex)")
                    }
                }
            }
        }
    }

    /// Exact feed publications matching a selected package link. URL query
    /// parameters are excluded because signed endpoints can rotate them.
    public func publications(
        bundleIdentifier: String, versionString: String, matching link: AppDownloadLink
    ) -> [Publication] {
        publications(bundleIdentifier: bundleIdentifier, versionString: versionString)
            .filter { Self.samePackageLink($0.link, link) }
    }

    private static func samePackageLink(_ lhs: AppDownloadLink, _ rhs: AppDownloadLink) -> Bool {
        guard lhs.platform == rhs.platform else { return false }
        let leftChecksum = lhs.checksum?.lowercased()
        let rightChecksum = rhs.checksum?.lowercased()
        if let leftChecksum, !leftChecksum.isEmpty,
            let rightChecksum, !rightChecksum.isEmpty
        {
            return leftChecksum == rightChecksum
        }
        return lhs.size == rhs.size
            && lhs.url.host?.lowercased() == rhs.url.host?.lowercased()
            && lhs.url.path == rhs.url.path
    }

    /// Which sources publish a given app, in catalog order.
    public func sources(publishing bundleIdentifier: String) -> [AppSource] {
        guard let entry = entry(bundleIdentifier: bundleIdentifier) else { return [] }
        return sources.filter { source in entry.sources.contains(source.id) }
    }

    // MARK: - Merging

    /// Merges two publishes of the same bundle identifier.
    ///
    /// Metadata from the first source wins for descriptive fields (it is the
    /// one the user ordered first); versions are unioned so an update listed
    /// by a secondary source is still visible.
    private static func merge(_ primary: StoreApp, with secondary: StoreApp) -> StoreApp {
        var versions = primary.versions
        for version in secondary.versions where !versions.contains(version) {
            versions.append(version)
        }
        versions.sort { $0.parsedVersion > $1.parsedVersion }

        return StoreApp(
            bundleIdentifier: primary.bundleIdentifier,
            name: primary.name,
            subtitle: primary.subtitle ?? secondary.subtitle,
            appDescription: primary.appDescription ?? secondary.appDescription,
            developerName: primary.developerName ?? secondary.developerName,
            iconURL: primary.iconURL ?? secondary.iconURL,
            screenshots: primary.screenshots
                + secondary.screenshots.filter {
                    !primary.screenshots.contains($0)
                },
            category: primary.category == .other ? secondary.category : primary.category,
            versions: versions,
            websiteURL: primary.websiteURL ?? secondary.websiteURL,
            featured: primary.featured == true || secondary.featured == true
                ? true : (primary.featured ?? secondary.featured)
        )
    }
}
