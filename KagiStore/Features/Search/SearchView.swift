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
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var signingStore: SigningStore

    @StateObject private var recents = RecentSearchesStore()
    @State private var searchText = ""
    @State private var scope: SearchScope = .all
    @State private var sortOrder = SearchSortOrder.relevance
    @State private var installedOnly = false
    @State private var searchResults: [String] = []
    @State private var matchingSuggestions: [String] = []

    private var searchTaskID: String {
        [
            searchText,
            scope.rawValue,
            sortOrder.rawValue,
            String(installedOnly),
            String(sourceStore.catalogRevision),
            String(sourceStore.recordsRevision),
            String(libraryStore.revision),
            String(signingStore.identityRevision),
            recents.terms.joined(separator: "|")
        ].joined(separator: "\u{1F}")
    }

    var body: some View {
        ZStack {
            screenBackground()
            VStack(spacing: 12) {
                StoreRootBar(title: "Search") {
                    EmptyView()
                }
                SourceRefreshBanner()
                SearchBarView(
                    text: $searchText,
                    placeholder: "Search apps, sources, certificates")
                Picker("Scope", selection: $scope) {
                    ForEach(SearchScope.allCases) { scope in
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
                    if !matchingSuggestions.isEmpty {
                        SearchSuggestionsView(suggestions: matchingSuggestions) { term in
                            searchText = term
                            recents.record(term)
                        }
                    }
                    SearchResultsView(results: searchResults) { term in
                        searchText = term
                        recents.record(term)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal)
            .padding(.bottom)
            .frame(maxWidth: 760)
        }
        .onSubmit {
            recents.record(searchText)
        }
        .task(id: searchTaskID) {
            let certificateNames = signingStore.identities.map { $0.commonName ?? $0.label }
            let results = await SearchQueryService.shared.results(
                term: searchText,
                scope: scope,
                sortOrder: sortOrder,
                installedOnly: installedOnly,
                catalog: sourceStore.catalog,
                library: libraryStore.entries,
                sources: sourceStore.records,
                certificateNames: certificateNames,
                catalogRevision: sourceStore.catalogRevision,
                recordsRevision: sourceStore.recordsRevision,
                libraryRevision: libraryStore.revision,
                identityRevision: signingStore.identityRevision)
            let suggestions = await SearchQueryService.shared.recentSuggestions(
                recents.terms,
                matching: searchText)
            guard !Task.isCancelled else { return }
            searchResults = results
            matchingSuggestions = suggestions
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


}

private extension String {
    /// Trimmed once so the view code does not repeat the dance.
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
