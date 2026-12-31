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
    private let developerEntriesByKey: [String: [Entry]]
    private let releaseTrackEntriesByKey: [String: [Entry]]
    public let availableDevelopers: [String]
    public let availableReleaseTracks: [String]
    private let searchDocuments: [SearchDocument]
    private let searchDocumentsByCategory: [AppCategory: [SearchDocument]]
    private let searchSuggestionDocuments: [SearchSuggestionDocument]
    private let searchLocale: Locale
    /// Categories represented by at least one catalog entry, in display order.
    public let availableCategories: [AppCategory]
    /// Storefront shelves built once with the catalog, rather than during view rendering.
    public let editorial: Editorial
    private let editorialByCategory: [AppCategory: Editorial]
    private let orderedNews: [SourceNewsItem]
    /// Exact source publications grouped by bundle identifier and marketing version.
    private let publicationIndex: [PublicationLookupKey: [Publication]]

    /// Search fields are normalized once when the immutable catalog is built.
    private struct SearchDocument: Sendable {
        let entry: Entry
        let normalizedFields: [String]

        init(entry: Entry, locale: Locale) {
            self.entry = entry
            self.normalizedFields = [
                entry.app.name,
                entry.app.subtitle ?? "",
                entry.app.developerName ?? "",
                entry.app.bundleIdentifier,
            ].map { $0.folding(options: [.caseInsensitive], locale: locale) }
        }

        func matches(_ normalizedQuery: String) -> Bool {
            normalizedFields.contains { $0.contains(normalizedQuery) }
        }
    }
    private struct SearchSuggestionDocument: Sendable {
        let value: String
        let normalizedValue: String

        init(_ value: String, locale: Locale) {
            self.value = value
            self.normalizedValue = value.folding(options: [.caseInsensitive], locale: locale)
        }
    }

    private struct PublicationLookupKey: Hashable {
        let bundleIdentifier: String
        let versionString: String
    }

    private struct PackageChecksumKey: Hashable {
        let platform: AppDownloadLink.Platform
        let checksum: String
    }

    private struct PackageFallbackKey: Hashable {
        let platform: AppDownloadLink.Platform
        let size: Int64?
        let host: String
        let path: String
    }

    public init(sources: [AppSource]) {
        self.init(sources: sources, referenceDate: Date())
    }

    public init(sources: [AppSource], referenceDate: Date) {
        self.sources = sources
        var seenNews = Set<SourceNewsItem>()
        self.orderedNews = sources.flatMap(\.news)
            .filter { seenNews.insert($0).inserted }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }

        let appCapacity = sources.reduce(0) { $0 + $1.apps.count }
        var merged: [String: (app: StoreApp, sources: [URL])] = [:]
        var mergedSourceIDs: [String: Set<URL>] = [:]
        var order: [String] = []
        merged.reserveCapacity(appCapacity)
        mergedSourceIDs.reserveCapacity(appCapacity)
        order.reserveCapacity(appCapacity)

        for source in sources {
            for app in source.apps {
                let identifier = app.bundleIdentifier
                if var existing = merged[identifier] {
                    existing.app = Self.merge(existing.app, with: app)
                    if mergedSourceIDs[identifier, default: []].insert(source.id).inserted {
                        existing.sources.append(source.id)
                    }
                    merged[identifier] = existing
                } else {
                    merged[identifier] = (app, [source.id])
                    mergedSourceIDs[identifier] = [source.id]
                    order.append(identifier)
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
            // Feeds that never declared a category still deserve a shelf: the
            // heuristic files their emulators under Games rather than leaving
            // the tab empty after a perfectly good source is added.
            let category = CatalogCategoryHeuristic.category(for: entry.app)
            categoryEntries[category, default: []].append(entry)
        }
        self.index = sortedIndex
        self.entriesByCategory = categoryEntries

        var developersByKey: [String: [Entry]] = [:]
        var developerLabelsByKey: [String: String] = [:]
        var tracksByKey: [String: [Entry]] = [:]
        var presentTracks = Set<String>()
        for entry in sortedEntries {
            if let rawDeveloper = entry.app.developerName {
                let label = rawDeveloper.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = Self.facetKey(label)
                if !key.isEmpty {
                    developersByKey[key, default: []].append(entry)
                    developerLabelsByKey[key] = developerLabelsByKey[key] ?? label
                }
            }
            let tracks = Set(entry.app.versions.filter { $0.parsedVersion.isValid }.map { $0.channel ?? "stable" })
            for track in tracks {
                presentTracks.insert(track)
                tracksByKey[track, default: []].append(entry)
            }
        }
        self.developerEntriesByKey = developersByKey
        self.releaseTrackEntriesByKey = tracksByKey
        self.availableDevelopers = developerLabelsByKey.values.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        let nonStableTracks = presentTracks.filter { $0 != "stable" }.sorted()
        self.availableReleaseTracks = (presentTracks.contains("stable") ? ["stable"] : []) + nonStableTracks

        let locale = Locale.current
        self.searchLocale = locale
        let documents = sortedEntries.map { SearchDocument(entry: $0, locale: locale) }
        self.searchDocuments = documents
        var documentsByCategory: [AppCategory: [SearchDocument]] = [:]
        documentsByCategory.reserveCapacity(categoryEntries.count)
        for document in documents {
            let category = CatalogCategoryHeuristic.category(for: document.entry.app)
            documentsByCategory[category, default: []].append(document)
        }
        self.searchDocumentsByCategory = documentsByCategory
        var suggestionDocuments: [SearchSuggestionDocument] = []
        var seenSuggestions = Set<String>()
        for entry in sortedEntries {
            for candidate in [entry.app.name, entry.app.developerName].compactMap({ $0 }) {
                let identity = candidate.lowercased()
                guard seenSuggestions.insert(identity).inserted else { continue }
                suggestionDocuments.append(SearchSuggestionDocument(candidate, locale: locale))
            }
        }
        self.searchSuggestionDocuments = suggestionDocuments
        self.availableCategories = AppCategory.allCases.filter {
            categoryEntries[$0]?.isEmpty == false
        }
        self.editorial = Editorial(entries: sortedEntries, referenceDate: referenceDate)
        self.editorialByCategory = categoryEntries.mapValues {
            Editorial(entries: $0, referenceDate: referenceDate)
        }

        var publicationsByKey: [PublicationLookupKey: [Publication]] = [:]
        publicationsByKey.reserveCapacity(appCapacity)
        for (sourceIndex, source) in sources.enumerated() {
            for (appIndex, app) in source.apps.enumerated() {
                for (versionIndex, version) in app.versions.enumerated() {
                    let key = PublicationLookupKey(
                        bundleIdentifier: app.bundleIdentifier,
                        versionString: version.versionString)
                    var seenChecksums = Set<PackageChecksumKey>()
                    var seenFallbacks = Set<PackageFallbackKey>()
                    var seenFallbacksWithoutChecksum = Set<PackageFallbackKey>()
                    for (linkIndex, link) in version.links.enumerated() {
                        let fallback = Self.packageFallbackKey(link)
                        let normalizedChecksum = link.checksum?.lowercased()
                        let checksum =
                            normalizedChecksum?.isEmpty == false
                            ? normalizedChecksum : nil
                        let isDuplicate: Bool
                        if let checksum {
                            isDuplicate =
                                seenChecksums.contains(PackageChecksumKey(platform: link.platform, checksum: checksum))
                                || seenFallbacksWithoutChecksum.contains(fallback)
                        } else {
                            isDuplicate = seenFallbacks.contains(fallback)
                        }
                        guard !isDuplicate else { continue }
                        if let checksum {
                            seenChecksums.insert(PackageChecksumKey(platform: link.platform, checksum: checksum))
                        } else {
                            seenFallbacksWithoutChecksum.insert(fallback)
                        }
                        seenFallbacks.insert(fallback)
                        publicationsByKey[key, default: []].append(
                            Publication(
                                source: source, app: app, version: version, link: link,
                                recordDiscriminator: "\(sourceIndex).\(appIndex).\(versionIndex).\(linkIndex)"))
                    }
                }
            }
        }
        self.publicationIndex = publicationsByKey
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
        let candidates = category.map { searchDocumentsByCategory[$0] ?? [] } ?? searchDocuments
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return candidates.map(\.entry) }
        let normalizedQuery = needle.folding(options: [.caseInsensitive], locale: searchLocale)
        let matchingCategories = Set(AppCategory.allCases.filter { $0.matchesSearchTerm(needle) })
        return candidates.compactMap { document in
            document.matches(normalizedQuery) || matchingCategories.contains(document.entry.app.category)
                ? document.entry : nil
        }
    }
    /// Returns pre-indexed app-name and developer suggestions in catalog order.
    /// Recent-query priority and cross-list de-duplication remain the caller's responsibility.
    public func searchSuggestions(
        matching prefix: String, limit: Int, excluding identities: Set<String> = []
    ) -> [String] {
        let needle = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, limit > 0 else { return [] }
        let normalizedPrefix = needle.folding(options: [.caseInsensitive], locale: searchLocale)
        var results: [String] = []
        for document in searchSuggestionDocuments
        where document.normalizedValue.hasPrefix(normalizedPrefix) {
            let identity = document.value.lowercased()
            guard document.normalizedValue != normalizedPrefix, !identities.contains(identity) else {
                continue
            }
            results.append(document.value)
            if results.count == limit { break }
        }
        return results
    }

    /// Entries restricted to one category.
    public func entries(category: AppCategory) -> [Entry] {
        entriesByCategory[category] ?? []
    }

    /// Filters the alphabetical catalog using prebuilt category, publisher and release-track slices.
    public func filteredEntries(category: AppCategory? = nil, developer: String? = nil, releaseTrack: String? = nil) -> [Entry] {
        let developerKey = developer.map(Self.facetKey).flatMap { $0.isEmpty ? nil : $0 }
        let trackKey = releaseTrack.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .flatMap { $0.isEmpty ? nil : $0 }
        if let category, entriesByCategory[category] == nil { return [] }
        if let developerKey, developerEntriesByKey[developerKey] == nil { return [] }
        if let trackKey, releaseTrackEntriesByKey[trackKey] == nil { return [] }
        let slices: [[Entry]] = [
            category.flatMap { entriesByCategory[$0] },
            developerKey.flatMap { developerEntriesByKey[$0] },
            trackKey.flatMap { releaseTrackEntriesByKey[$0] },
        ].compactMap { $0 }
        guard let seedIndex = slices.indices.min(by: { slices[$0].count < slices[$1].count }) else {
            return entries
        }
        let seed = slices[seedIndex]
        guard slices.count > 1 else { return seed }
        let requiredIDs = slices.enumerated()
            .filter { $0.offset != seedIndex }
            .map { Set($0.element.map { $0.app.bundleIdentifier }) }
        return seed.filter { entry in
            requiredIDs.allSatisfy { $0.contains(entry.app.bundleIdentifier) }
        }
    }

    public func releaseVersion(for entry: Entry, track: String?) -> AppVersion? {
        guard let track, !track.isEmpty else { return entry.newestVersion }
        let normalized = track.lowercased()
        return entry.app.versions.filter { ($0.channel ?? "stable") == normalized && $0.parsedVersion.isValid }
            .max { lhs, rhs in
                if lhs.parsedVersion != rhs.parsedVersion { return lhs.parsedVersion < rhs.parsedVersion }
                return (lhs.date ?? .distantPast) < (rhs.date ?? .distantPast)
            }
    }

    private static func facetKey(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale.current)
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
        publicationIndex[
            PublicationLookupKey(
                bundleIdentifier: bundleIdentifier, versionString: versionString)] ?? []
    }

    /// Publications for one selected release track. This prevents a stable
    /// build and beta build with the same marketing version from sharing links.
    public func publications(bundleIdentifier: String, version: AppVersion) -> [Publication] {
        publications(bundleIdentifier: bundleIdentifier, versionString: version.versionString)
            .filter { $0.version.channel == version.channel }
    }

    /// Exact feed publications matching a selected package link. URL query
    /// parameters are excluded because signed endpoints can rotate them.
    public func publications(
        bundleIdentifier: String, versionString: String, matching link: AppDownloadLink
    ) -> [Publication] {
        publications(bundleIdentifier: bundleIdentifier, versionString: versionString)
            .filter { Self.samePackageLink($0.link, link) }
    }

    private static func packageFallbackKey(_ link: AppDownloadLink) -> PackageFallbackKey {
        PackageFallbackKey(
            platform: link.platform,
            size: link.size,
            host: link.url.host?.lowercased() ?? "",
            path: link.url.path)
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
        return packageFallbackKey(lhs) == packageFallbackKey(rhs)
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
        var seenVersions = Set(primary.versions)
        versions.reserveCapacity(primary.versions.count + secondary.versions.count)
        for version in secondary.versions where seenVersions.insert(version).inserted {
            versions.append(version)
        }
        versions.sort { $0.parsedVersion > $1.parsedVersion }

        var screenshots = primary.screenshots
        var seenScreenshots = Set(primary.screenshots)
        screenshots.reserveCapacity(primary.screenshots.count + secondary.screenshots.count)
        for screenshot in secondary.screenshots where seenScreenshots.insert(screenshot).inserted {
            screenshots.append(screenshot)
        }

        return StoreApp(
            bundleIdentifier: primary.bundleIdentifier,
            name: primary.name,
            subtitle: primary.subtitle ?? secondary.subtitle,
            appDescription: primary.appDescription ?? secondary.appDescription,
            developerName: primary.developerName ?? secondary.developerName,
            iconURL: primary.iconURL ?? secondary.iconURL,
            screenshots: screenshots,
            category: primary.category == .other ? secondary.category : primary.category,
            versions: versions,
            websiteURL: primary.websiteURL ?? secondary.websiteURL,
            featured: primary.featured == true || secondary.featured == true
                ? true : (primary.featured ?? secondary.featured)
        )
    }
}
