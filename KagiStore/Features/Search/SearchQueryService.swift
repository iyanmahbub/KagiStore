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
    case all, apps, library, sources, certificates

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "All"
        case .apps: "Apps"
        case .library: "Library"
        case .sources: "Sources"
        case .certificates: "Certs"
        }
    }
}

/// Performs catalog/library filtering, name sorting, and result de-duplication
/// away from SwiftUI rendering. Reuses the last few query results while the
/// underlying store revisions remain unchanged.
actor SearchQueryService {
    static let shared = SearchQueryService()

    private struct Key: Hashable {
        let term: String
        let scope: SearchScope
        let sortOrder: SearchSortOrder
        let installedOnly: Bool
        let catalogRevision: UInt64
        let recordsRevision: UInt64
        let libraryRevision: UInt64
        let identityRevision: UInt64
    }

    private var cache: [Key: [String]] = [:]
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
        identityRevision: UInt64
    ) -> [String] {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }

        let key = Key(
            term: term,
            scope: scope,
            sortOrder: sortOrder,
            installedOnly: installedOnly,
            catalogRevision: catalogRevision,
            recordsRevision: recordsRevision,
            libraryRevision: libraryRevision,
            identityRevision: identityRevision)
        if let cached = cache[key] { return cached }

        let installedIdentifiers = Set(library.map(\.bundleIdentifier))
        var matches: [String] = []

        switch scope {
        case .apps:
            let query = AppsScopeQuery(term)
            for entry in catalog.entries where query.matches(
                appName: entry.app.name,
                bundleIdentifier: entry.app.bundleIdentifier)
                && (!installedOnly || installedIdentifiers.contains(entry.app.bundleIdentifier))
            {
                matches.append(entry.app.name)
            }
        case .library:
            let query = LibraryScopeQuery(term)
            for entry in library where query.matches(entryName: entry.name) {
                matches.append(entry.name)
            }
        case .sources:
            let query = SourcesScopeQuery(term)
            for source in sources where query.matches(sourceName: source.displayName) {
                matches.append(source.displayName)
            }
        case .certificates:
            let query = CertificatesScopeQuery(term)
            for name in certificateNames where query.matches(commonName: name) {
                matches.append(name)
            }
        case .all:
            let query = AllScopeQuery(term)
            for entry in catalog.entries where query.matches(
                appName: entry.app.name,
                sourceName: "",
                certificateName: "")
                && (!installedOnly || installedIdentifiers.contains(entry.app.bundleIdentifier))
            {
                matches.append(entry.app.name)
            }
            for entry in library where query.matches(
                appName: entry.name,
                sourceName: "",
                certificateName: "")
            {
                matches.append(entry.name)
            }
            for source in sources where query.matches(
                appName: "",
                sourceName: source.displayName,
                certificateName: "")
            {
                matches.append(source.displayName)
            }
            for name in certificateNames where query.matches(
                appName: "",
                sourceName: "",
                certificateName: name)
            {
                matches.append(name)
            }
        }

        if sortOrder == .name {
            matches.sort {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
        }
        var seen = Set<String>()
        let unique = matches.filter { seen.insert($0).inserted }
        cache[key] = unique
        cacheOrder.append(key)
        if cacheOrder.count > 32 {
            let expired = cacheOrder.removeFirst()
            cache.removeValue(forKey: expired)
        }
        return unique
    }

    func recentSuggestions(_ terms: [String], matching rawPrefix: String) -> [String] {
        let prefix = rawPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return [] }
        return terms.filter {
            $0 != prefix
                && $0.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil
        }
        .prefix(5)
        .map { $0 }
    }
}
