//
//  SearchQueryService.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import KagiStoreKit

/// Search scopes used by the search surface and its actor-backed index query.
enum SearchScope: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all, apps, games, library, sources, certificates, activity

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "All"
        case .apps: "Apps"
        case .games: "Games"
        case .library: "Library"
        case .sources: "Sources"
        case .certificates: "Certs"
        case .activity: "Activity"
        }
    }

    var supportsCatalogFilters: Bool {
        self == .all || self == .apps || self == .games
    }
}

enum SearchCompatibilityFilter: String, CaseIterable, Hashable, Sendable {
    case all, compatible, incompatible, unknown

    var label: String {
        switch self {
        case .all: "Any compatibility"
        case .compatible: "Supports this iOS"
        case .incompatible: "Requires newer iOS"
        case .unknown: "Compatibility unknown"
        }
    }
}

enum SearchResultDestination: Hashable, Sendable {
    case app(bundleIdentifier: String)
    case game(bundleIdentifier: String)
    case library(bundleIdentifier: String)
    case source(URL)
    case certificate(String)
    case activity(String)
}

struct SearchResult: Identifiable, Hashable, Sendable {
    let title: String
    let subtitle: String
    let destination: SearchResultDestination
    /// The exact source chosen for a source-filtered app result.
    let sourceID: URL?
    let sortDate: Date?
    let relevance: Int
    private let subtitleKey: String?
    private let subtitleArguments: [String]

    init(
        title: String, subtitle: String, destination: SearchResultDestination,
        sourceID: URL? = nil, sortDate: Date? = nil, relevance: Int = 0,
        subtitleKey: String? = nil, subtitleArguments: [String] = []
    ) {
        self.title = title
        self.subtitle = subtitle
        self.destination = destination
        self.sourceID = sourceID
        self.sortDate = sortDate
        self.relevance = relevance
        self.subtitleKey = subtitleKey
        self.subtitleArguments = subtitleArguments
    }

    /// Raw subtitles remain stable for indexing and tests. Localization is
    /// resolved when rendered, so a cached actor result is locale-independent.
    var localizedSubtitle: String {
        guard let subtitleKey else { return subtitle }
        let format = NSLocalizedString(subtitleKey, comment: "")
        guard !subtitleArguments.isEmpty else { return format }
        return String(format: format, arguments: subtitleArguments.map { $0 as CVarArg })
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.subtitle == rhs.subtitle
            && lhs.destination == rhs.destination && lhs.sourceID == rhs.sourceID
            && lhs.sortDate == rhs.sortDate && lhs.relevance == rhs.relevance
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(title)
        hasher.combine(subtitle)
        hasher.combine(destination)
        hasher.combine(sourceID)
        hasher.combine(sortDate)
        hasher.combine(relevance)
    }

    var id: String {
        switch destination {
        case .app(let bundleIdentifier): "app:\(bundleIdentifier)"
        case .game(let bundleIdentifier): "game:\(bundleIdentifier)"
        case .library(let bundleIdentifier): "library:\(bundleIdentifier)"
        case .source(let url): "source:\(Self.sourceIdentity(url))"
        case .certificate(let name): "certificate:\(name)"
        case .activity(let activityID): "activity:\(activityID)"
        }
    }

    /// Feed URLs may contain private query parameters. Keep those values out
    /// of accessibility identifiers and SwiftUI row identity.
    private static func sourceIdentity(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

/// Safe, searchable summary of one queue/history row. It intentionally omits
/// paths, download URLs, credentials, and raw server diagnostics.
struct SearchActivityRecord: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let searchableText: String
    let status: String
    let updatedAt: Date?
}

/// Performs catalog/library filtering, sorting, and result de-duplication
/// away from SwiftUI rendering. Search hits retain their canonical domain and
/// source identity so selection can route to the right app/source/activity.
actor SearchQueryService {
    static let shared = SearchQueryService()

    private struct Key: Hashable {
        let term: String
        let scope: SearchScope
        let sortOrder: SearchSortOrder
        let installedOnly: Bool
        let sourceFilter: URL?
        let categoryFilter: AppCategory?
        let developerFilter: String?
        let releaseTrackFilter: String?
        let compatibilityFilter: SearchCompatibilityFilter
        let currentOSVersion: String
        let catalogRevision: UInt64
        let recordsRevision: UInt64
        let libraryRevision: UInt64
        let identityRevision: UInt64
        let activityRevision: String
    }

    private var cache: [Key: [SearchResult]] = [:]
    private var cacheOrder: [Key] = []

    func results(
        term rawTerm: String,
        scope: SearchScope,
        sortOrder: SearchSortOrder,
        installedOnly: Bool,
        catalog: SourceCatalog,
        library: [LibraryEntry],
        sources: [SourceRecord],
        certificateNames: [String],
        catalogRevision: UInt64,
        recordsRevision: UInt64,
        libraryRevision: UInt64,
        identityRevision: UInt64,
        sourceFilter: URL? = nil,
        categoryFilter: AppCategory? = nil,
        developerFilter: String? = nil,
        releaseTrackFilter: String? = nil,
        compatibilityFilter: SearchCompatibilityFilter = .all,
        currentOSVersion: String = "",
        activityRecords: [SearchActivityRecord] = [],
        activityRevision: String = ""
    ) -> [SearchResult] {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCatalogConstraints =
            scope.supportsCatalogFilters
            && (installedOnly || sourceFilter != nil || categoryFilter != nil
                || developerFilter?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                || releaseTrackFilter?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                || compatibilityFilter != .all)
        guard !term.isEmpty || hasCatalogConstraints else { return [] }

        let key = Key(
            term: term, scope: scope, sortOrder: sortOrder,
            installedOnly: installedOnly, sourceFilter: sourceFilter,
            categoryFilter: categoryFilter,
            developerFilter: developerFilter.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) },
            releaseTrackFilter: releaseTrackFilter,
            compatibilityFilter: compatibilityFilter,
            currentOSVersion: currentOSVersion,
            catalogRevision: catalogRevision, recordsRevision: recordsRevision,
            libraryRevision: libraryRevision, identityRevision: identityRevision,
            activityRevision: activityRevision)
        if let cached = cache[key] {
            cacheOrder.removeAll { $0 == key }
            cacheOrder.append(key)
            return cached
        }

        let installedByBundle = Dictionary(
            library.map { ($0.bundleIdentifier, $0) },
            uniquingKeysWith: { first, _ in first })
        let sourceNames = Dictionary(
            sources.map { ($0.feedURL, $0.displayName) },
            uniquingKeysWith: { first, _ in first })
        var matches: [SearchResult] = []

        if scope == .apps || scope == .games || scope == .all {
            let query = AppsScopeQuery(term)
            let matchingCategories = Set(AppCategory.allCases.filter { $0.matchesSearchTerm(term) })
            let candidates = catalog.filteredEntries(
                category: categoryFilter,
                developer: developerFilter,
                releaseTrack: releaseTrackFilter)
            for entry in candidates {
                let catalogCategory = CatalogCategoryHeuristic.category(for: entry.app)
                guard scope != .games || catalogCategory == .games,
                    sourceFilter == nil || entry.sources.contains(sourceFilter!),
                    compatibilityMatches(
                        catalog.releaseVersion(for: entry, track: releaseTrackFilter)?.minOSVersion,
                        filter: compatibilityFilter,
                        currentOSVersion: currentOSVersion),
                    (query.matches(
                        appName: entry.app.name,
                        bundleIdentifier: entry.app.bundleIdentifier,
                        developerName: entry.app.developerName,
                        subtitle: entry.app.subtitle)
                        || matchingCategories.contains(catalogCategory))
                else { continue }

                let installed = installedByBundle[entry.app.bundleIdentifier]
                guard !installedOnly || installed != nil else { continue }
                // Preserve a source only when the user actually filtered to it.
                // Otherwise App Details chooses among exact publishers of the
                // selected version/link instead of inheriting an arbitrary feed.
                let selectedSource = sourceFilter
                let sourceName = selectedSource.flatMap { sourceNames[$0] }
                let sourceLabel = sourceName.map { " · \($0)" } ?? ""
                let status =
                    installed == nil
                    ? "App · \(entry.app.bundleIdentifier)\(sourceLabel)"
                    : "In Library · \(entry.app.bundleIdentifier)\(sourceLabel)"
                let subtitleKey = installed == nil ? "App · %@" : "In Library · %@"
                let destination: SearchResultDestination =
                    scope == .games
                        || (scope == .all && catalogCategory == .games)
                    ? .game(bundleIdentifier: entry.app.bundleIdentifier)
                    : .app(bundleIdentifier: entry.app.bundleIdentifier)
                let relevance = relevanceScore(
                    title: entry.app.name,
                    searchable: [entry.app.bundleIdentifier, entry.app.developerName, entry.app.subtitle]
                        .compactMap { $0 }.joined(separator: " "),
                    term: term)
                matches.append(
                    SearchResult(
                        title: entry.app.name,
                        subtitle: status,
                        destination: destination,
                        sourceID: selectedSource,
                        sortDate: catalog.releaseVersion(for: entry, track: releaseTrackFilter)?.date,
                        relevance: relevance == 0 && matchingCategories.contains(catalogCategory) ? 10 : relevance,
                        subtitleKey: subtitleKey,
                        subtitleArguments: [entry.app.bundleIdentifier + sourceLabel]))
            }
        }

        if !term.isEmpty && (scope == .library || scope == .all) {
            let query = LibraryScopeQuery(term)
            let matchedCatalogBundles = Set(
                matches.compactMap { result -> String? in
                    switch result.destination {
                    case .app(let identifier), .game(let identifier): return identifier
                    default: return nil
                    }
                })
            for entry in library
            where query.matches(entryName: entry.name)
                || entry.bundleIdentifier.localizedCaseInsensitiveContains(term)
            {
                // Prefer the Store detail when the same app already matched;
                // a distinct Library name must still be searchable when it did not.
                if scope == .all && matchedCatalogBundles.contains(entry.bundleIdentifier) { continue }
                matches.append(
                    SearchResult(
                        title: entry.name,
                        subtitle: "Library · \(entry.bundleIdentifier) · \(entry.versionString)",
                        destination: .library(bundleIdentifier: entry.bundleIdentifier),
                        sourceID: originURL(entry.origin),
                        sortDate: entry.importedAt,
                        relevance: relevanceScore(
                            title: entry.name, searchable: entry.bundleIdentifier, term: term),
                        subtitleKey: "Library · %@ · %@",
                        subtitleArguments: [entry.bundleIdentifier, entry.versionString]))
            }
        }

        if !term.isEmpty && (scope == .sources || scope == .all) {
            let query = SourcesScopeQuery(term)
            for source in sources
            where query.matches(
                sourceName: source.displayName, feedURL: source.feedURL)
            {
                matches.append(
                    SearchResult(
                        title: source.displayName,
                        subtitle: source.lastError == nil ? "Source" : "Source · refresh issue",
                        destination: .source(source.feedURL),
                        sourceID: source.feedURL,
                        sortDate: source.lastChecked,
                        relevance: relevanceScore(
                            title: source.displayName,
                            searchable: [source.feedURL.host, source.feedURL.path]
                                .compactMap { $0 }.joined(separator: " "),
                            term: term),
                        subtitleKey: source.lastError == nil ? "Source" : "Source · refresh issue"))
            }
        }

        if !term.isEmpty && (scope == .certificates || scope == .all) {
            let query = CertificatesScopeQuery(term)
            for name in certificateNames where query.matches(commonName: name) {
                matches.append(
                    SearchResult(
                        title: name,
                        subtitle: "Signing identity",
                        destination: .certificate(name),
                        relevance: relevanceScore(title: name, searchable: name, term: term),
                        subtitleKey: "Signing identity"))
            }
        }

        if !term.isEmpty && (scope == .activity || scope == .all) {
            for activity in activityRecords
            where
                activity.title.localizedCaseInsensitiveContains(term)
                || activity.searchableText.localizedCaseInsensitiveContains(term)
                || activity.status.localizedCaseInsensitiveContains(term)
            {
                matches.append(
                    SearchResult(
                        title: activity.title,
                        subtitle: activity.status,
                        destination: .activity(activity.id),
                        sortDate: activity.updatedAt,
                        relevance: relevanceScore(
                            title: activity.title,
                            searchable: "\(activity.searchableText) \(activity.status)",
                            term: term),
                        subtitleKey: activity.status))
            }
        }

        switch sortOrder {
        case .name:
            matches.sort(by: nameOrdered)
        case .newest:
            matches.sort { lhs, rhs in
                switch (lhs.sortDate, rhs.sortDate) {
                case let (left?, right?) where left != right: return left > right
                case (_?, nil): return true
                case (nil, _?): return false
                default: return nameOrdered(lhs, rhs)
                }
            }
        case .relevance:
            matches.sort { lhs, rhs in
                lhs.relevance == rhs.relevance
                    ? nameOrdered(lhs, rhs)
                    : lhs.relevance > rhs.relevance
            }
        }
        var seen = Set<String>()
        let unique = matches.filter { seen.insert($0.id).inserted }
        cache[key] = unique
        cacheOrder.append(key)
        if cacheOrder.count > 32 {
            let expired = cacheOrder.removeFirst()
            cache.removeValue(forKey: expired)
        }
        return unique
    }

    func suggestions(
        _ recentTerms: [String], matching rawPrefix: String,
        catalog: SourceCatalog, limit: Int = 5
    ) -> [String] {
        let prefix = rawPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty, limit > 0 else { return [] }
        var values: [String] = []
        var seen = Set<String>()
        func append(_ candidate: String) {
            guard candidate.caseInsensitiveCompare(prefix) != .orderedSame,
                candidate.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil,
                seen.insert(candidate.lowercased()).inserted
            else { return }
            values.append(candidate)
        }
        for term in recentTerms {
            append(term)
            if values.count >= limit { return values }
        }
        let indexedSuggestions = catalog.searchSuggestions(
            matching: prefix,
            limit: max(0, limit - values.count),
            excluding: seen)
        values.append(contentsOf: indexedSuggestions)
        return values
    }

    private func compatibilityMatches(
        _ minimumOS: String?, filter: SearchCompatibilityFilter, currentOSVersion: String
    ) -> Bool {
        switch filter {
        case .all: return true
        case .unknown: return minimumOS == nil
        case .compatible:
            guard let minimumOS, !currentOSVersion.isEmpty else { return false }
            return VersionNumber(minimumOS) <= VersionNumber(currentOSVersion)
        case .incompatible:
            guard let minimumOS, !currentOSVersion.isEmpty else { return false }
            return VersionNumber(minimumOS) > VersionNumber(currentOSVersion)
        }
    }

    private func relevanceScore(title: String, searchable: String, term: String) -> Int {
        if title.localizedCaseInsensitiveCompare(term) == .orderedSame { return 100 }
        if title.range(of: term, options: [.caseInsensitive, .anchored]) != nil { return 80 }
        if title.localizedCaseInsensitiveContains(term) { return 60 }
        return searchable.localizedCaseInsensitiveContains(term) ? 20 : 0
    }

    private func nameOrdered(_ lhs: SearchResult, _ rhs: SearchResult) -> Bool {
        let comparison = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
    }

    private func originURL(_ origin: LibraryEntry.Origin) -> URL? {
        if case .source(let url) = origin { return url }
        return nil
    }
}
