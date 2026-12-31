//
//  AppsCatalogView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Apps tab: the merged catalog with category chips and per-app details.
/// A native List provides bounded, virtualized rows on both iPhone and iPad.
/// Search is the Search tab's job, so this screen keeps no query of its own.
struct AppsCatalogView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var headerProgress: CGFloat = 0
    @State private var showPackageImporter = false
    @State private var showAddSource = false
    @SceneStorage("store.apps.category") private var storedCategory = ""
    private var selectedCategory: AppCategory? {
        get { AppCategory(rawValue: storedCategory) }
        set { storedCategory = newValue?.rawValue ?? "" }
    }
    @State private var selectedApp: StoreApp?
    @State private var selectedAppSourceFeedURL: URL?
    @State private var pendingNavigationTask: Task<Void, Never>?
    @State private var selectedShelf: StoreShelfDestination?
    @State private var selectedPublisher: SourceCatalog.Editorial.Publisher?
    @State private var results: [SourceCatalog.Entry] = []
    @State private var completedResultsTaskID: String?

    private var resultsTaskID: String {
        "\(sourceStore.catalogRevision)|\(selectedCategory?.rawValue ?? "all")"
    }

    private var isBrowsing: Bool { selectedCategory == nil }

    private var isResultsPending: Bool { completedResultsTaskID != resultsTaskID }
    private var editorial: SourceCatalog.Editorial { sourceStore.catalog.editorial }

    /// Preserve the selected category during initial loading, but clear it
    /// after a successful catalog change if that category disappeared.
    private func restoreAvailableCategoryIfNeeded() {
        guard !sourceStore.catalog.entries.isEmpty,
            let selectedCategory,
            !sourceStore.catalog.availableCategories.contains(selectedCategory)
        else { return }
        self.selectedCategory = nil
    }

    var body: some View {
        VStack(spacing: 0) {
            catalogList
                .frame(maxWidth: sizeClass == .regular ? Theme.Layout.regularContentMaximumWidth : .infinity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.backdrop)
        .sheet(item: $selectedApp) { app in
            AppDetailsView(app: app, initialSourceFeedURL: selectedAppSourceFeedURL)
                // Rebuild the detail state when a same-app deep link selects
                // another source feed while the sheet is already presented.
                .id("\(app.bundleIdentifier)|\(selectedAppSourceFeedURL?.absoluteString ?? "default")")
                .kagiEnvironment()
        }
        .sheet(item: $selectedShelf) { destination in
            StoreShelfView(destination: destination) { selectedShelf = nil }
        }
        .sheet(item: $selectedPublisher) { publisher in
            StorePublisherView(publisher: publisher) { selectedPublisher = nil }
        }
        .onChange(of: selectedApp) { _, app in
            if app == nil { selectedAppSourceFeedURL = nil }
        }
        .onAppear(perform: schedulePendingNavigation)
        .onDisappear {
            pendingNavigationTask?.cancel()
            pendingNavigationTask = nil
        }
        .onChange(of: environment.pendingSourcesOpen) { _, open in
            guard open else { return }
            schedulePendingNavigation()
        }
        .onChange(of: environment.pendingAppDetailRequest) { _, request in
            guard request != nil else { return }
            schedulePendingNavigation()
        }
        .onChange(of: sourceStore.catalogRevision) { _, _ in
            restoreAvailableCategoryIfNeeded()
            schedulePendingNavigation()
        }
        .task(id: resultsTaskID) {
            let taskID = resultsTaskID
            let snapshot = sourceStore.catalog
            let matching = await SourceCatalogSearchService.shared.search(
                catalog: snapshot,
                query: "",
                category: selectedCategory)
            guard !Task.isCancelled, taskID == resultsTaskID else { return }
            results = matching
            completedResultsTaskID = taskID
        }
    }

    private var catalogList: some View {
        List {
            SourceRefreshBanner()

            if sourceStore.catalog.entries.isEmpty {
                appsEmptyState
            } else {
                categoryBar
                if isBrowsing {
                    if !editorial.featured.isEmpty {
                        StoreFeaturedBannerCarousel(entries: Array(editorial.featured.prefix(6))) {
                            present($0)
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 10, trailing: 0))
                    }
                    if !sourceStore.catalog.entries.isEmpty {
                        SectionHeader(title: "Top Charts", actionTitle: "See All") {
                            selectedShelf = .charts
                        }
                        StoreTopChartsRail(entries: Array(sourceStore.catalog.entries.prefix(9))) {
                            present($0)
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
                    }
                    StoreCollectionsShortcut { selectedShelf = .collections }
                    if !editorial.publishers.isEmpty {
                        SectionHeader(title: "From the Developers")
                        StorePublisherRail(publishers: editorial.publishers) { selectedPublisher = $0 }
                    }
                    if !editorial.recent.isEmpty {
                        SectionHeader(title: "Recently Updated", actionTitle: "See All") { selectedShelf = .charts }
                        ForEach(editorial.recent.prefix(3), id: \.app.bundleIdentifier) { entry in
                            Button {
                                present(entry.app)
                            } label: {
                                StoreAppRow(entry: entry)
                            }
                            .buttonStyle(.plain)
                            .storeAppActions(for: entry.app, sourceURL: entry.sources.first) { present(entry.app) }
                        }
                    }
                }
                if isResultsPending {
                    ProgressView(LocalizedStringKey(isBrowsing ? "Loading apps…" : "Searching…"))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Theme.Spacing.section)
                } else if results.isEmpty, !isBrowsing {
                    EmptyStateView(
                        icon: "magnifyingglass", title: "No matching apps",
                        message: "Try a different name, developer, or category.")
                } else if !results.isEmpty {
                    SectionHeader(title: isBrowsing ? "All Apps" : (selectedCategory?.displayName ?? "Search Results"))
                    ForEach(results, id: \.app.bundleIdentifier) { entry in
                        Button {
                            present(entry.app)
                        } label: {
                            StoreAppRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .storeAppActions(for: entry.app, sourceURL: entry.sources.first) { present(entry.app) }
                        .accessibilityLabel("\(entry.app.name), \(entry.app.developerName ?? "App")")
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(
            EdgeInsets(
                top: Theme.Spacing.xSmall,
                leading: Theme.Layout.horizontalScreenInset,
                bottom: Theme.Spacing.xSmall,
                trailing: Theme.Layout.horizontalScreenInset
            )
        )
        // Room for the compact rail and the floating button: the last shelf row
        // used to end underneath them, which read as a cropped list.
        .contentMargins(.bottom, 76, for: .scrollContent)
        .refreshable {
            await sourceStore.refreshAll()
            libraryStore.checkForUpdates(catalog: sourceStore.catalog)
        }
        .tracksStoreHeader($headerProgress, scrollSplit: $environment.rootScrollSplit)
        .packageImporter(isPresented: $showPackageImporter)
        .sheet(isPresented: $showAddSource) {
            SourceAddSheet()
                .kagiEnvironment()
        }
        .storeNavigation(title: "Apps") {
            ToolbarItem(placement: .topBarLeading) {
                StoreHeaderButton(
                    systemImage: "plus.circle",
                    accessibilityLabel: "Add Source",
                    identifier: "store.addSource"
                ) {
                    showAddSource = true
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                // Not Refresh: pull-to-refresh already owns that gesture, and a
                // corner button that fetched the same catalog competed with it.
                // The corner shows App Updates, with a badge for what is waiting.
                StoreUpdatesButton()
                StoreAvatarButton()
            }
        }
    }

    /// Nothing in the catalog yet: the same three beginnings as Today.
    private var appsEmptyState: some View {
        StoreEditorialEmptyState(
            eyebrow: "Apps",
            title: sourceStore.isRefreshing
                ? "Loading sources…"
                : (!sourceStore.lastRefreshErrors.isEmpty ? "Couldn't load apps" : "No apps yet"),
            message: !sourceStore.lastRefreshErrors.isEmpty
                ? "No saved app catalog is available. Retry the source refresh or check your source repositories."
                : "A source feed fills this tab. Sources merge into one catalog, deduplicated by bundle identifier; a package from Files lands in your Library.",
            systemImage: "square.stack.3d.up.fill",
            actions: [
                .init(
                    id: "add-source", title: "Add Source", systemImage: "square.stack.3d.up",
                    isProminent: true
                ) {
                    environment.profileRequest = ProfileSheetRequest(target: .sources)
                },
                .init(id: "guided-setup", title: "Guided Setup", systemImage: "wand.and.stars") {
                    environment.guidedSetupRequested = true
                },
                .init(id: "import", title: "Import IPA / TIPA", systemImage: "doc.badge.plus") {
                    showPackageImporter = true
                },
            ])
    }

    private func present(_ app: StoreApp) {
        selectedAppSourceFeedURL = nil
        selectedApp = app
    }

    /// A deep link can arrive before this tab has ever been shown, so pending
    /// source and app-detail routes are checked on appear as well as on change.
    private func schedulePendingNavigation() {
        // Multiple environment changes can arrive in one run-loop turn
        // (tab, bundle ID, source URL, and catalog revision). Keep only the
        // newest consumer so an older yielded task cannot consume a newer route.
        pendingNavigationTask?.cancel()
        pendingNavigationTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            if environment.pendingSourcesOpen {
                environment.pendingSourcesOpen = false
                environment.profileRequest = ProfileSheetRequest(target: .sources)
            }
            if let pending = environment.pendingAppDetailRequest,
                let entry = sourceStore.catalog.entry(bundleIdentifier: pending.bundleIdentifier),
                let request = environment.consumeAppDetail(for: .apps, category: entry.app.category)
            {
                selectedAppSourceFeedURL = request.sourceURL
                selectedApp = entry.app
            }
        }
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.small) {
                CategoryChip(
                    title: "All",
                    isSelected: selectedCategory == nil,
                    identifier: "store.category.all"
                ) {
                    selectedCategory = nil
                }
                ForEach(sourceStore.catalog.availableCategories, id: \.self) { category in
                    CategoryChip(
                        title: category.displayName,
                        isSelected: selectedCategory == category,
                        identifier: "store.category.\(category.rawValue)"
                    ) {
                        selectedCategory = selectedCategory == category ? nil : category
                    }
                }
            }
            .padding(.vertical, Theme.Spacing.xSmall)
        }
    }
}
