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
    // Category is safe to restore as a stable enum value. Source URLs stay in
    // memory only: feed URLs may contain private query parameters.
    @SceneStorage("search.category") private var storedCategoryFilter = ""
    @SceneStorage("search.developer") private var storedDeveloperFilter = ""
    @SceneStorage("search.releaseTrack") private var storedReleaseTrackFilter = ""
    @State private var sourceFilter: URL?
    @SceneStorage("search.compatibility") private var storedCompatibilityFilter = SearchCompatibilityFilter.all.rawValue
    @State private var resultLimit = 50
    @State private var searchResults: [SearchResult] = []
    @State private var matchingSuggestions: [String] = []
    @State private var completedSearchTaskID: String?
    @State private var completedSuggestionsTaskID: String?
    @State private var showSourceDiscovery = false
    @State private var headerProgress: CGFloat = 0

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
            case .some(.tunnel):
                return item.completionNotice?.hasPrefix("InstallationProxy confirmed") == true
                    ? "Installed on paired device" : "Device installation unconfirmed"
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

    private var compatibilityFilter: SearchCompatibilityFilter {
        get { SearchCompatibilityFilter(rawValue: storedCompatibilityFilter) ?? .all }
        set { storedCompatibilityFilter = newValue.rawValue }
    }

    private var compatibilityFilterSelection: Binding<SearchCompatibilityFilter> {
        Binding(get: { compatibilityFilter }, set: { compatibilityFilter = $0 })
    }

    private var categoryFilter: AppCategory? {
        get { AppCategory(rawValue: storedCategoryFilter) }
        set { storedCategoryFilter = newValue?.rawValue ?? "" }
    }

    private var categoryFilterSelection: Binding<AppCategory?> {
        Binding(get: { categoryFilter }, set: { categoryFilter = $0 })
    }

    private var developerFilter: String? {
        get { storedDeveloperFilter.isEmpty ? nil : storedDeveloperFilter }
        set { storedDeveloperFilter = newValue ?? "" }
    }

    private var releaseTrackFilter: String? {
        get { storedReleaseTrackFilter.isEmpty ? nil : storedReleaseTrackFilter }
        set { storedReleaseTrackFilter = newValue ?? "" }
    }

    private var developerFilterSelection: Binding<String?> {
        Binding(get: { developerFilter }, set: { developerFilter = $0 })
    }

    private var releaseTrackFilterSelection: Binding<String?> {
        Binding(get: { releaseTrackFilter }, set: { releaseTrackFilter = $0 })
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
        let selectedScope = scope
        let identityRevision: UInt64 =
            selectedScope == .all || selectedScope == .certificates
            ? signingStore.identityRevision : 0
        let activityRevision: UInt64 =
            selectedScope == .all || selectedScope == .activity
            ? downloadStore.searchActivityRevision : 0
        let components: [String] = [
            searchText,
            selectedScope.rawValue,
            sortOrder.rawValue,
            String(installedOnly),
            sourceFilter?.absoluteString ?? "all-sources",
            categoryFilter?.rawValue ?? "all-categories",
            developerFilter ?? "all-developers",
            releaseTrackFilter ?? "all-release-tracks",
            compatibilityFilter.rawValue,
            currentOSVersion,
            String(sourceStore.catalogRevision),
            String(sourceStore.recordsRevision),
            String(libraryStore.revision),
            String(identityRevision),
            String(activityRevision),
        ]
        return components.joined(separator: "\u{1F}")
    }

    private var suggestionsTaskID: String {
        [searchText, String(sourceStore.catalogRevision), recents.terms.joined(separator: "\u{1F}")]
            .joined(separator: "\u{1E}")
    }

    private var isSearching: Bool { completedSearchTaskID != searchTaskID }

    private var hasActiveCatalogFilters: Bool {
        scope.supportsCatalogFilters
            && (categoryFilter != nil || developerFilter != nil || releaseTrackFilter != nil
                || sourceFilter != nil || installedOnly || compatibilityFilter != .all)
    }

    /// Category browsing belongs only to catalog scopes. Library, source,
    /// certificate, and activity scopes show their own search guidance instead.
    private var isBrowsingCategories: Bool {
        searchText.trimmed.isEmpty && scope.supportsCatalogFilters && !hasActiveCatalogFilters
    }

    private var emptyScopePrompt: String {
        switch scope {
        case .all: "Search apps, games, your Library, sources, certificates, and activity."
        case .apps: "Search apps by name, bundle identifier, developer, or category."
        case .games: "Search games by name, bundle identifier, or developer."
        case .library: "Search your Library by app name or bundle identifier."
        case .sources: "Search repositories by name or feed URL."
        case .certificates: "Search signing identities by certificate name."
        case .activity: "Search download and signing activity."
        }
    }

    /// One tile per category the sources actually publish, then `All Apps`.
    private var categoryTiles: [SearchCategoryGrid.Tile] {
        let catalog = sourceStore.catalog
        if scope == .games {
            return [SearchCategoryGrid.Tile(category: .games, count: catalog.entries(category: .games).count)]
        }
        let published = catalog.availableCategories.map { category in
            SearchCategoryGrid.Tile(
                category: category,
                count: catalog.entries(category: category).count)
        }
        return published + [SearchCategoryGrid.Tile(category: nil, count: catalog.entries.count)]
    }

    var body: some View {
        VStack(spacing: 0) {
            searchList
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tracksStoreHeader($headerProgress, scrollSplit: $environment.rootScrollSplit)
        }
        .background(Theme.backdrop)
        // The field belongs to the navigation bar: it collapses with the title,
        // it is focusable from the keyboard's search key, and it never scrolls
        // away with the list it filters.
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("Apps, games, sources, certificates")
        )
        .searchSuggestions {
            if !searchText.trimmed.isEmpty {
                ForEach(matchingSuggestions.prefix(6), id: \.self) { term in
                    Text(term).searchCompletion(term)
                }
            }
        }
        .onSubmit(of: .search) {
            recents.record(searchText)
        }
        .sheet(isPresented: $showSourceDiscovery) {
            SourceDiscoveryView()
                .environmentObject(sourceStore)
                .kagiEnvironment()
        }
        .storeNavigation(title: "Search") {
            ToolbarItem(placement: .topBarLeading) {
                StoreHeaderButton(
                    systemImage: "square.stack.3d.up",
                    accessibilityLabel: "Discover sources",
                    identifier: "search.discoverSources"
                ) {
                    showSourceDiscovery = true
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                StoreAvatarButton()
            }
        }
        .task(id: searchTaskID) {
            let taskID = searchTaskID
            if searchText.trimmed.isEmpty && (!scope.supportsCatalogFilters || !hasActiveCatalogFilters) {
                guard !Task.isCancelled, taskID == searchTaskID else { return }
                searchResults = []
                resultLimit = 50
                completedSearchTaskID = taskID
                return
            }
            if !searchText.trimmed.isEmpty {
                do {
                    try await Task.sleep(nanoseconds: 220_000_000)
                } catch {
                    return
                }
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
                developerFilter: developerFilter,
                releaseTrackFilter: releaseTrackFilter,
                compatibilityFilter: compatibilityFilter,
                currentOSVersion: currentOSVersion,
                activityRecords: scope == .all || scope == .activity ? downloadStore.searchActivitySnapshot : [],
                activityRevision: String(scope == .all || scope == .activity ? downloadStore.searchActivityRevision : 0))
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
            refreshErrorNotice
            scopePickerSection
            sourceDiscoverySection
            filtersSection
            searchResultsSections
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
        .contentMargins(.bottom, 76, for: .scrollContent)
        .scrollDismissesKeyboard(.immediately)
    }

    @ViewBuilder
    private var refreshErrorNotice: some View {
        if !sourceStore.lastRefreshErrors.isEmpty {
            Label(
                "Some repositories could not refresh; search uses their last saved catalog data where available.",
                systemImage: "wifi.exclamationmark"
            )
            .font(.caption)
            .foregroundStyle(Theme.warning)
        }
    }

    private var scopePickerSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.small) {
                    ForEach(SearchScope.allCases) { option in
                        let isSelected = scope == option
                        Button {
                            scopeSelection.wrappedValue = option
                        } label: {
                            Text(LocalizedStringKey(option.label))
                                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? Theme.accent : Theme.primary)
                                .padding(.horizontal, Theme.Spacing.medium)
                                .frame(minHeight: Theme.Control.minimumHitTarget)
                                .background(isSelected ? Theme.tintSoft : Theme.card, in: Capsule())
                                .overlay {
                                    Capsule().strokeBorder(
                                        isSelected ? Theme.accent.opacity(0.34) : Theme.separator.opacity(0.55),
                                        lineWidth: 1)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("search.scope.\(option.id)")
                    }
                }
                .padding(.vertical, Theme.Spacing.xSmall)
            }
            .contentMargins(.horizontal, 1, for: .scrollContent)
            .accessibilityLabel("Search scope")
            .accessibilityHint("Choose which content area to search.")
            .accessibilityIdentifier("search.scope")
        } header: {
            Text("Search in")
        }
    }

    @ViewBuilder
    private var sourceDiscoverySection: some View {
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
    }

    private var filtersSection: some View {
        SearchFiltersView(
            sortOrder: sortOrderSelection,
            installedOnly: $installedOnly,
            sourceFilter: $sourceFilter,
            categoryFilter: categoryFilterSelection,
            developerFilter: developerFilterSelection,
            releaseTrackFilter: releaseTrackFilterSelection,
            compatibilityFilter: compatibilityFilterSelection,
            sources: sourceStore.catalog.sources,
            categories: sourceStore.catalog.availableCategories,
            developers: sourceStore.catalog.availableDevelopers,
            releaseTracks: sourceStore.catalog.availableReleaseTracks,
            showsCatalogFilters: scope.supportsCatalogFilters)
    }

    @ViewBuilder
    private var searchResultsSections: some View {
        if isBrowsingCategories {
            Section {
                SearchCategoryGrid(tiles: categoryTiles) { category in
                    storedCategoryFilter = category?.rawValue ?? ""
                    recents.record(category?.displayName ?? "All Apps")
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
            } header: {
                Text("Browse Categories")
            }
            recentsSection
        } else if searchText.trimmed.isEmpty && !hasActiveCatalogFilters {
            emptyScopeSection
            recentsSection
        } else {
            categoryBackSection
            suggestionsResultsSection
            resultContentSection
            showMoreResultsButton
        }
    }

    @ViewBuilder
    private var emptyScopeSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                Text("Search \(scope.label)")
                    .font(.headline)
                    .foregroundStyle(Theme.primary)
                Text(emptyScopePrompt)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("search.scope.prompt")
        }
    }

    @ViewBuilder
    private var categoryBackSection: some View {
        if searchText.trimmed.isEmpty, let categoryFilter {
            Section {
                Button {
                    storedCategoryFilter = ""
                } label: {
                    Label("All Categories", systemImage: "chevron.backward")
                        .font(.subheadline.weight(.medium))
                }
                .accessibilityIdentifier("search.browse.back")
            } header: {
                Text(LocalizedStringKey(categoryFilter.displayName))
            }
        }
    }

    @ViewBuilder
    private var suggestionsResultsSection: some View {
        if !searchText.trimmed.isEmpty,
            completedSuggestionsTaskID == suggestionsTaskID,
            !matchingSuggestions.isEmpty
        {
            Section {
                SearchSuggestionsView(suggestions: Array(matchingSuggestions.prefix(6))) { term in
                    searchText = term
                    recents.record(term)
                }
            } header: {
                Text("Suggestions")
            }
        }
    }

    @ViewBuilder
    private var resultContentSection: some View {
        if isSearching {
            Section {
                HStack(spacing: Theme.Spacing.medium) {
                    ProgressView()
                        .controlSize(.regular)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xSmall) {
                        Text("Searching")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.primary)
                        Text("Searching apps, sources, Library, and activity…")
                            .font(.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Searching")
                .accessibilityValue(searchText.trimmed.isEmpty ? scope.label : searchText)
                .accessibilityIdentifier("search.progress")
            } header: {
                Text("Results")
            }
        } else {
            Section {
                SearchResultsView(
                    results: Array(searchResults.prefix(resultLimit)),
                    query: searchText,
                    hasActiveFilters: scope.supportsCatalogFilters && hasActiveCatalogFilters
                ) { result in
                    recents.record(searchText)
                    open(result)
                } onResetFilters: {
                    installedOnly = false
                    sourceFilter = nil
                    storedCategoryFilter = ""
                    storedDeveloperFilter = ""
                    storedReleaseTrackFilter = ""
                    storedCompatibilityFilter = SearchCompatibilityFilter.all.rawValue
                    storedSortOrder = SearchSortOrder.relevance.rawValue
                }
            } header: {
                HStack {
                    Text("Results")
                    Spacer()
                    Text(searchResults.count.formatted())
                        .foregroundStyle(Theme.secondary)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("search.results.header")
            }
        }
    }

    @ViewBuilder
    private var showMoreResultsButton: some View {
        if !isSearching && searchResults.count > resultLimit {
            Button("Show more results") { resultLimit += 50 }
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityHint("Loads the next 50 matching results.")
                .accessibilityIdentifier("search.more")
        }
    }

    private func open(_ result: SearchResult) {
        switch result.destination {
        case .app(let bundleIdentifier):
            environment.requestAppDetail(bundleIdentifier: bundleIdentifier, sourceURL: result.sourceID, tab: .apps)
        case .game(let bundleIdentifier):
            environment.requestAppDetail(bundleIdentifier: bundleIdentifier, sourceURL: result.sourceID, tab: .games)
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
        Section {
            if recents.terms.isEmpty {
                Text("No recent searches yet.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.tertiary)
                    .frame(minHeight: Theme.Control.minimumHitTarget, alignment: .leading)
                    .accessibilityIdentifier("search.recents.empty")
            } else {
                SearchSuggestionsView(
                    suggestions: Array(recents.terms.prefix(6)),
                    onRemove: { recents.remove($0) }
                ) { term in
                    searchText = term
                    recents.record(term)
                }
            }
        } header: {
            HStack {
                Text("Recent")
                Spacer()
                if !recents.terms.isEmpty {
                    Button("Clear") { recents.clear() }
                        .font(.subheadline)
                        .frame(minWidth: Theme.Control.minimumHitTarget, minHeight: Theme.Control.minimumHitTarget)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Clear recent searches")
                        .accessibilityHint("Removes all saved recent search terms.")
                        .accessibilityIdentifier("search.recents.clear")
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
