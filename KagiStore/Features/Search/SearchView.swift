//
//  SearchView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Full search host. One native List owns the complete screen and its
/// virtualized results, avoiding nested scroll/layout containers.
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
        VStack(spacing: 0) {
            StoreRootBar(title: "Search") {
                EmptyView()
            }

            searchList
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.backdrop)
        .onSubmit { recents.record(searchText) }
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

    private var searchList: some View {
        List {
            SourceRefreshBanner()
            SearchBarView(text: $searchText, placeholder: "Search apps, sources, certificates")
            Picker("Scope", selection: $scope) {
                ForEach(SearchScope.allCases) { scope in
                    Text(scope.label).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            SearchFiltersView(sortOrder: $sortOrder, installedOnly: $installedOnly)

            if searchText.trimmed.isEmpty {
                recentsSection
            } else {
                SearchSuggestionsView(suggestions: matchingSuggestions) { term in
                    searchText = term
                    recents.record(term)
                }
                SearchResultsView(results: searchResults) { term in
                    searchText = term
                    recents.record(term)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
        .scrollDismissesKeyboard(.immediately)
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
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
