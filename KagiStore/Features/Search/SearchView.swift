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
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var environment: AppEnvironment

    @StateObject private var recents = RecentSearchesStore()
    @SceneStorage("search.query") private var searchText = ""
    @SceneStorage("search.scope") private var storedScope = SearchScope.all.rawValue
    @SceneStorage("search.sort") private var storedSortOrder = SearchSortOrder.relevance.rawValue
    @SceneStorage("search.installedOnly") private var installedOnly = false
    @State private var sourceFilter: URL?
    @State private var categoryFilter: AppCategory?
    @State private var compatibilityFilter: SearchCompatibilityFilter = .all
    @State private var resultLimit = 50
    @State private var searchResults: [SearchResult] = []
    @State private var matchingSuggestions: [String] = []
    @State private var completedSearchTaskID: String?
    @State private var completedSuggestionsTaskID: String?
    @State private var showSourceDiscovery = false

    private var activityRecords: [SearchActivityRecord] {
        var byID: [String: SearchActivityRecord] = [:]
        for item in downloadStore.items {
            let provenance = item.librarySourceProvenance
            let searchableText = [
                item.title, item.libraryBundleIdentifier,
                provenance?.appRecordID, provenance?.version,
            ].compactMap { $0 }.joined(separator: " ")
            byID[item.id.uuidString] = SearchActivityRecord(
                id: item.id.uuidString,
                title: item.title,
                searchableText: searchableText,
                status: activityStatus(item),
                updatedAt: item.createdAt)
        }
        for record in downloadStore.signingHistory {
            let title = record.displayName ?? record.packageName
            let searchText = [
                record.packageName, record.displayName, record.bundleIdentifier,
                record.version, record.sourceProvenance?.feedID.host,
                record.sourceProvenance?.appRecordID, record.sourceProvenance?.version,
                record.sourceProvenance?.linkID,
                record.certificateName, record.presetName,
                record.deliveryStatus?.displayName,
            ].compactMap { $0 }.joined(separator: " ")
            let status = [record.outcome.rawValue, record.deliveryStatus?.displayName]
                .compactMap { $0 }.joined(separator: " · ")
            byID[record.id.uuidString] = SearchActivityRecord(
                id: record.id.uuidString,
                title: title,
                searchableText: searchText,
                status: status,
                updatedAt: record.signedAt)
        }
        return byID.values.sorted {
            if $0.updatedAt != $1.updatedAt {
                return ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast)
            }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    private var activitySignature: String {
        guard scope == .all || scope == .activity else { return "" }
        return activityRecords.map { "\($0.id):\($0.title):\($0.status):\($0.searchableText)" }
            .joined(separator: ";")
    }

    private var currentOSVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    private func activityStatus(_ item: DownloadStore.Item) -> String {
        switch item.state {
        case .queued: return "Queued"
        case .running: return "In progress"
        case .paused: return "Paused"
        case .verifying: return "Verifying package"
        case .finished:
            guard item.isInstall else {
                return item.libraryBundleIdentifier == nil ? "Downloaded" : "Stored in Library"
            }
            switch item.deliveryChannel {
            case .some(.export): return "Signed IPA exported · not installed"
            case .some(.ota): return "OTA handoff accepted · installation unconfirmed"
            case .some(.tunnel): return "Device installation unconfirmed"
            case .none: return "Delivery stage finished · verify result"
            }
        case .failed:
            switch item.restoredHistoryState {
            case "completed": return "Completed previously · verify result"
            case "interrupted": return "Interrupted · not replayed"
            default: return "Failed"
            }
        case .cancelled: return "Cancelled"
        }
    }

    private var scope: SearchScope {
        get { SearchScope(rawValue: storedScope) ?? .all }
        set { storedScope = newValue.rawValue }
    }

    private var sortOrder: SearchSortOrder {
        get { SearchSortOrder(rawValue: storedSortOrder) ?? .relevance }
        set { storedSortOrder = newValue.rawValue }
    }

    private var scopeSelection: Binding<SearchScope> {
        Binding(get: { scope }, set: { storedScope = $0.rawValue })
    }

    private var sortOrderSelection: Binding<SearchSortOrder> {
        Binding(get: { sortOrder }, set: { storedSortOrder = $0.rawValue })
    }

    private var searchTaskID: String {
        [
            searchText, scope.rawValue, sortOrder.rawValue, String(installedOnly),
            sourceFilter?.absoluteString ?? "all-sources",
            categoryFilter?.rawValue ?? "all-categories",
            compatibilityFilter.rawValue, currentOSVersion,
            String(sourceStore.catalogRevision), String(sourceStore.recordsRevision),
            String(libraryStore.revision),
            String(scope == .all || scope == .certificates ? signingStore.identityRevision : 0),
            activitySignature,
        ].joined(separator: "\u{1F}")
    }

    private var suggestionsTaskID: String {
        [searchText, String(sourceStore.catalogRevision), recents.terms.joined(separator: "\u{1F}")]
            .joined(separator: "\u{1E}")
    }

    private var isSearching: Bool { completedSearchTaskID != searchTaskID }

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
        .sheet(isPresented: $showSourceDiscovery) {
            SourceDiscoveryView()
                .environmentObject(sourceStore)
        }
        .task(id: searchTaskID) {
            let taskID = searchTaskID
            if searchText.trimmed.isEmpty {
                guard !Task.isCancelled, taskID == searchTaskID else { return }
                searchResults = []
                resultLimit = 50
                completedSearchTaskID = taskID
                return
            }
            do {
                try await Task.sleep(nanoseconds: 220_000_000)
            } catch {
                return
            }
            let certificateNames = signingStore.identities.map { $0.commonName ?? $0.label }
            let snapshot = sourceStore.catalog
            let results = await SearchQueryService.shared.results(
                term: searchText,
                scope: scope,
                sortOrder: sortOrder,
                installedOnly: installedOnly,
                catalog: snapshot,
                library: libraryStore.entries,
                sources: sourceStore.records,
                certificateNames: certificateNames,
                catalogRevision: sourceStore.catalogRevision,
                recordsRevision: sourceStore.recordsRevision,
                libraryRevision: libraryStore.revision,
                identityRevision: signingStore.identityRevision,
                sourceFilter: sourceFilter,
                categoryFilter: categoryFilter,
                compatibilityFilter: compatibilityFilter,
                currentOSVersion: currentOSVersion,
                activityRecords: scope == .all || scope == .activity ? activityRecords : [],
                activityRevision: activitySignature)
            guard !Task.isCancelled, taskID == searchTaskID else { return }
            searchResults = results
            resultLimit = 50
            completedSearchTaskID = taskID
        }
        .task(id: suggestionsTaskID) {
            let taskID = suggestionsTaskID
            let suggestions = await SearchQueryService.shared.suggestions(
                recents.terms,
                matching: searchText,
                catalog: sourceStore.catalog)
            guard !Task.isCancelled, taskID == suggestionsTaskID else { return }
            matchingSuggestions = suggestions
            completedSuggestionsTaskID = taskID
        }
    }

    private var searchList: some View {
        List {
            SourceRefreshBanner()
            if !sourceStore.lastRefreshErrors.isEmpty {
                Label(
                    "Some repositories could not refresh; search uses their last saved catalog data where available.",
                    systemImage: "wifi.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
            SearchBarView(text: $searchText, placeholder: "Search apps, games, sources, certificates", accessibilityID: "search")
            Picker("Scope", selection: scopeSelection) {
                ForEach(SearchScope.allCases) { scope in
                    Text(LocalizedStringKey(scope.label)).tag(scope)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("search.scope")
            if scope == .sources {
                Section {
                    Button {
                        showSourceDiscovery = true
                    } label: {
                        Label("Discover source repositories on GitHub", systemImage: "magnifyingglass")
                    }
                    Button {
                        environment.pendingRoute = .sources
                    } label: {
                        Label("Manage your sources", systemImage: "folder")
                    }
                } header: {
                    Text("Source discovery")
                } footer: {
                    Text("GitHub results are unverified candidates; review and validate each feed before adding.")
                }
            }
            SearchFiltersView(
                sortOrder: sortOrderSelection,
                installedOnly: $installedOnly,
                sourceFilter: $sourceFilter,
                categoryFilter: $categoryFilter,
                compatibilityFilter: $compatibilityFilter,
                sources: sourceStore.catalog.sources,
                categories: sourceStore.catalog.availableCategories,
                showsCatalogFilters: scope.supportsCatalogFilters)

            if searchText.trimmed.isEmpty {
                recentsSection
            } else {
                if completedSuggestionsTaskID == suggestionsTaskID, !matchingSuggestions.isEmpty {
                    SearchSuggestionsView(suggestions: matchingSuggestions) { term in
                        searchText = term
                        recents.record(term)
                    }
                }
                if isSearching {
                    HStack(spacing: Theme.Spacing.small) {
                        ProgressView()
                        Text("Searching apps, sources, Library, and activity…")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("search.progress")
                } else {
                    SearchResultsView(results: Array(searchResults.prefix(resultLimit))) { result in
                        recents.record(searchText)
                        open(result)
                    }
                }
                if !isSearching && searchResults.count > resultLimit {
                    Button("Show more results") { resultLimit += 50 }
                        .frame(maxWidth: .infinity)
                        .font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("search.more")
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

    private func open(_ result: SearchResult) {
        switch result.destination {
        case .app(let bundleIdentifier):
            environment.requestAppDetail(bundleIdentifier: bundleIdentifier, sourceURL: result.sourceID, tab: .apps)
            environment.pendingRoute = .apps
        case .game(let bundleIdentifier):
            environment.requestAppDetail(bundleIdentifier: bundleIdentifier, sourceURL: result.sourceID, tab: .games)
            environment.pendingRoute = .games
        case .library(let bundleIdentifier):
            environment.pendingLibraryDetail = bundleIdentifier
            environment.pendingRoute = .library
        case .source(let url):
            environment.pendingSourceDetail = url
            environment.pendingRoute = .sources
        case .certificate:
            environment.profileRequest = ProfileSheetRequest(target: .certificates)
        case .activity(let activityID):
            environment.pendingDownloadActivityID = activityID
            environment.pendingDownloadsOpen = true
            environment.pendingRoute = .library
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
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
