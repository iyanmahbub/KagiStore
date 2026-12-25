//
//  SearchQueryService.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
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

    init(
        title: String, subtitle: String, destination: SearchResultDestination,
        sourceID: URL? = nil, sortDate: Date? = nil, relevance: Int = 0
    ) {
        self.title = title
        self.subtitle = subtitle
        self.destination = destination
        self.sourceID = sourceID
        self.sortDate = sortDate
        self.relevance = relevance
    }

    var id: String {
        switch destination {
        case .app(let bundleIdentifier): "app:\(bundleIdentifier)"
        case .game(let bundleIdentifier): "game:\(bundleIdentifier)"
        case .library(let bundleIdentifier): "library:\(bundleIdentifier)"
        case .source(let url): "source:\(url.absoluteString)"
        case .certificate(let name): "certificate:\(name)"
        case .activity(let activityID): "activity:\(activityID)"
        }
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
        compatibilityFilter: SearchCompatibilityFilter = .all,
        currentOSVersion: String = "",
        activityRecords: [SearchActivityRecord] = [],
        activityRevision: String = ""
    ) -> [SearchResult] {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }

        let key = Key(
            term: term, scope: scope, sortOrder: sortOrder,
            installedOnly: installedOnly, sourceFilter: sourceFilter,
            categoryFilter: categoryFilter,
            compatibilityFilter: compatibilityFilter,
            currentOSVersion: currentOSVersion,
            catalogRevision: catalogRevision, recordsRevision: recordsRevision,
            libraryRevision: libraryRevision, identityRevision: identityRevision,
            activityRevision: activityRevision)
        if let cached = cache[key] { return cached }

        let installedByBundle = Dictionary(
            library.map { ($0.bundleIdentifier, $0) },
            uniquingKeysWith: { first, _ in first })
        let sourceNames = Dictionary(
            sources.map { ($0.feedURL, $0.displayName) },
            uniquingKeysWith: { first, _ in first })
        var matches: [SearchResult] = []

        if scope == .apps || scope == .games || scope == .all {
            let query = AppsScopeQuery(term)
            for entry in catalog.entries {
                guard scope != .games || entry.app.category == .games,
                    categoryFilter == nil || entry.app.category == categoryFilter,
                    sourceFilter == nil || entry.sources.contains(sourceFilter!),
                    compatibilityMatches(
                        entry.newestVersion?.minOSVersion,
                        filter: compatibilityFilter,
                        currentOSVersion: currentOSVersion),
                    query.matches(
                        appName: entry.app.name,
                        bundleIdentifier: entry.app.bundleIdentifier,
                        developerName: entry.app.developerName,
                        subtitle: entry.app.subtitle)
                else { continue }

                let installed = installedByBundle[entry.app.bundleIdentifier]
                guard !installedOnly || installed != nil else { continue }
                // Preserve a source only when the user actually filtered to it.
                // Otherwise App Details chooses among exact publishers of the
                // selected version/link instead of inheriting an arbitrary feed.
                let selectedSource = sourceFilter
                let sourceName = selectedSource.flatMap { sourceNames[$0] }
                let sourceLabel = sourceName.map { " · \($0)" } ?? ""
                let status = installed == nil
                    ? "App · \(entry.app.bundleIdentifier)\(sourceLabel)"
                    : "In Library · \(entry.app.bundleIdentifier)\(sourceLabel)"
                let destination: SearchResultDestination = scope == .games
                    ? .game(bundleIdentifier: entry.app.bundleIdentifier)
                    : .app(bundleIdentifier: entry.app.bundleIdentifier)
                matches.append(SearchResult(
                    title: entry.app.name,
                    subtitle: status,
                    destination: destination,
                    sourceID: selectedSource,
                    sortDate: entry.newestVersion?.date,
                    relevance: relevanceScore(
                        title: entry.app.name,
                        searchable: [entry.app.bundleIdentifier, entry.app.developerName, entry.app.subtitle]
                            .compactMap { $0 }.joined(separator: " "),
                        term: term)))
            }
        }

        if scope == .library || scope == .all {
            let query = LibraryScopeQuery(term)
            let catalogBundles = Set(catalog.entries.map(\.app.bundleIdentifier))
            for entry in library where query.matches(entryName: entry.name)
                || entry.bundleIdentifier.localizedCaseInsensitiveContains(term)
            {
                // A Store app with the same bundle ID opens its Store detail,
                // which can present the current Get/Update action.
                if scope == .all && catalogBundles.contains(entry.bundleIdentifier) { continue }
                matches.append(SearchResult(
                    title: entry.name,
                    subtitle: "Library · \(entry.bundleIdentifier) · \(entry.versionString)",
                    destination: .library(bundleIdentifier: entry.bundleIdentifier),
                    sourceID: originURL(entry.origin),
                    sortDate: entry.importedAt,
                    relevance: relevanceScore(
                        title: entry.name, searchable: entry.bundleIdentifier, term: term)))
            }
        }

        if scope == .sources || scope == .all {
            let query = SourcesScopeQuery(term)
            for source in sources where query.matches(
                sourceName: source.displayName, feedURL: source.feedURL)
            {
                matches.append(SearchResult(
                    title: source.displayName,
                    subtitle: source.lastError == nil ? "Source" : "Source · refresh issue",
                    destination: .source(source.feedURL),
                    sourceID: source.feedURL,
                    sortDate: source.lastChecked,
                    relevance: relevanceScore(
                        title: source.displayName,
                        searchable: [source.feedURL.host, source.feedURL.path]
                            .compactMap { $0 }.joined(separator: " "),
                        term: term)))
            }
        }

        if scope == .certificates || scope == .all {
            let query = CertificatesScopeQuery(term)
            for name in certificateNames where query.matches(commonName: name) {
                matches.append(SearchResult(
                    title: name,
                    subtitle: "Signing identity",
                    destination: .certificate(name),
                    relevance: relevanceScore(title: name, searchable: name, term: term)))
            }
        }

        if scope == .activity || scope == .all {
            for activity in activityRecords where
                activity.title.localizedCaseInsensitiveContains(term)
                    || activity.searchableText.localizedCaseInsensitiveContains(term)
                    || activity.status.localizedCaseInsensitiveContains(term)
            {
                matches.append(SearchResult(
                    title: activity.title,
                    subtitle: activity.status,
                    destination: .activity(activity.id),
                    sortDate: activity.updatedAt,
                    relevance: relevanceScore(
                        title: activity.title,
                        searchable: "\(activity.searchableText) \(activity.status)",
                        term: term)))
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
        for term in recentTerms where term.range(
            of: prefix, options: [.caseInsensitive, .anchored]) != nil
        {
            if term.caseInsensitiveCompare(prefix) != .orderedSame { values.append(term) }
        }
        for entry in catalog.entries {
            for candidate in [entry.app.name, entry.app.developerName].compactMap({ $0 })
            where candidate.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil {
                values.append(candidate)
            }
        }
        var seen = Set<String>()
        return values.filter { seen.insert($0.lowercased()).inserted }.prefix(limit).map { $0 }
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
