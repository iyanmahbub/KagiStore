//
//  SearchView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Full search host: scopes, filters, recents, and suggestions over
/// the same stores the rest of the app renders — the surface the
/// inline Store field drills into.
struct SearchView: View {
    /// Which store a term is matched against.
    enum Scope: String, CaseIterable, Identifiable {
        case all, apps, library, sources, certificates
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return "All"
            case .apps: return "Apps"
            case .library: return "Library"
            case .sources: return "Sources"
            case .certificates: return "Certs"
            }
        }
    }

    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var signingStore: SigningStore

    @StateObject private var recents = RecentSearchesStore()
    @State private var searchText = ""
    @State private var scope: Scope = .all
    @State private var sortOrder = SearchFiltersView.SortOrder.relevance
    @State private var installedOnly = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Search")
                    .font(.largeTitle.weight(.bold))
                Spacer(minLength: 0)
            }
            SearchBarView(
                text: $searchText,
                placeholder: "Search apps, sources, certificates")
            Picker("Scope", selection: $scope) {
                ForEach(Scope.allCases) { scope in
                    Text(scope.label).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            SearchFiltersView(
                sortOrder: $sortOrder,
                installedOnly: $installedOnly)

            if searchText.trimmed.isEmpty {
                recentsSection
            } else {
                if !suggestions.isEmpty {
                    SearchSuggestionsView(suggestions: suggestions) { term in
                        searchText = term
                        recents.record(term)
                    }
                }
                SearchResultsView(results: results) { term in
                    searchText = term
                    recents.record(term)
                }
            }
        }
        .padding()
        .onSubmit {
            recents.record(searchText)
        }
    }

    private var recentsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Recent")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !recents.terms.isEmpty {
                    Button("Clear") { recents.clear() }
                        .font(.subheadline)
                }
            }
            if recents.terms.isEmpty {
                Text("No recent searches yet.")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
            } else {
                SearchSuggestionsView(suggestions: recents.terms) { term in
                    searchText = term
                }
            }
        }
    }

    /// Recent terms that continue the current prefix, newest first.
    private var suggestions: [String] {
        let prefix = searchText.trimmed
        guard !prefix.isEmpty else { return [] }
        return recents.terms.filter {
            $0 != prefix
                && $0.range(
                    of: prefix,
                    options: [
                        .caseInsensitive,
                        .anchored,
                    ]) != nil
        }
        .prefix(5)
        .map { $0 }
    }

    /// Display names the selected scope matches, in catalog order
    /// (alphabetical when the name sort is active), de-duplicated.
    private var results: [String] {
        let term = searchText.trimmed
        guard !term.isEmpty else { return [] }
        let installed = Set(libraryStore.entries.map(\.bundleIdentifier))
        var names: [String] = []

        switch scope {
        case .apps:
            let query = AppsScopeQuery(term)
            for entry in sourceStore.catalog.entries
            where query.matches(
                appName: entry.app.name,
                bundleIdentifier: entry.app.bundleIdentifier)
                && (!installedOnly
                    || installed.contains(entry.app.bundleIdentifier))
            {
                names.append(entry.app.name)
            }
        case .library:
            let query = LibraryScopeQuery(term)
            for entry in libraryStore.entries
            where query.matches(entryName: entry.name) {
                names.append(entry.name)
            }
        case .sources:
            let query = SourcesScopeQuery(term)
            for record in sourceStore.records
            where query.matches(sourceName: record.displayName) {
                names.append(record.displayName)
            }
        case .certificates:
            let query = CertificatesScopeQuery(term)
            for identity in signingStore.identities {
                let name = identity.commonName ?? identity.label
                if query.matches(commonName: name) {
                    names.append(name)
                }
            }
        case .all:
            let query = AllScopeQuery(term)
            for entry in sourceStore.catalog.entries
            where query.matches(
                appName: entry.app.name,
                sourceName: "",
                certificateName: "")
                && (!installedOnly
                    || installed.contains(entry.app.bundleIdentifier))
            {
                names.append(entry.app.name)
            }
            for entry in libraryStore.entries
            where query.matches(
                appName: entry.name,
                sourceName: "",
                certificateName: "")
            {
                names.append(entry.name)
            }
            for record in sourceStore.records
            where query.matches(
                appName: "",
                sourceName: record.displayName,
                certificateName: "")
            {
                names.append(record.displayName)
            }
            for identity in signingStore.identities {
                let name = identity.commonName ?? identity.label
                if query.matches(
                    appName: "",
                    sourceName: "",
                    certificateName: name)
                {
                    names.append(name)
                }
            }
        }

        if sortOrder == .name {
            names.sort {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
        }
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }
}

private extension String {
    /// Trimmed once so the view code does not repeat the dance.
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
