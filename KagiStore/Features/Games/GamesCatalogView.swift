//
//  GamesCatalogView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Games tab: a filtered projection of existing source data — no separate
/// backend. UIKit-backed List cells keep catalog layout bounded on every size.
struct GamesCatalogView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var headerProgress: CGFloat = 0
    @State private var showPackageImporter = false
    @State private var showAddSource = false
    @State private var selectedApp: StoreApp?
    @State private var selectedAppSourceFeedURL: URL?
    @State private var pendingNavigationTask: Task<Void, Never>?
    @State private var selectedShelf: StoreShelfDestination?
    @State private var selectedPublisher: SourceCatalog.Editorial.Publisher?

    private var games: [SourceCatalog.Entry] {
        sourceStore.catalog.entries(category: .games)
    }

    private var editorial: SourceCatalog.Editorial { sourceStore.catalog.editorial(category: .games) }

    private var featuredGames: [SourceCatalog.Entry] {
        editorial.featuredExcludingHero
    }

    private var recentlyUpdatedGames: [SourceCatalog.Entry] { editorial.recent }

    var body: some View {
        VStack(spacing: 0) {
            gamesList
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
            StoreShelfView(destination: destination, category: .games) { selectedShelf = nil }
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
        .onChange(of: environment.pendingAppDetailRequest) { _, request in
            guard request != nil else { return }
            schedulePendingNavigation()
        }
        .onChange(of: sourceStore.catalogRevision) { _, _ in
            schedulePendingNavigation()
        }
    }

    private func schedulePendingNavigation() {
        // Coalesce rapid deep-link updates; only the latest pending request
        // may consume the shared AppEnvironment navigation payload.
        pendingNavigationTask?.cancel()
        pendingNavigationTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            guard let pending = environment.pendingAppDetailRequest,
                let entry = sourceStore.catalog.entry(bundleIdentifier: pending.bundleIdentifier),
                entry.app.category == .games,
                let request = environment.consumeAppDetail(for: .games, category: entry.app.category)
            else { return }
            selectedAppSourceFeedURL = request.sourceURL
            selectedApp = entry.app
        }
    }

    private func present(_ app: StoreApp) {
        selectedAppSourceFeedURL = nil
        selectedApp = app
    }

    private var gamesList: some View {
        List {
            SourceRefreshBanner()
            if games.isEmpty {
                gamesEmptyState
            } else {
                if let hero = editorial.hero {
                    StoreEditorialHero(hero: hero) { present($0) }
                }
                StoreCollectionsShortcut { selectedShelf = .collections }
                if !featuredGames.isEmpty {
                    StoreFeaturedBannerCarousel(entries: Array(featuredGames.prefix(6))) { present($0) }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 10, trailing: 0))
                }
                if !games.isEmpty {
                    SectionHeader(title: "Top Charts", actionTitle: "See All") { selectedShelf = .charts }
                    StoreTopChartsRail(entries: Array(games.prefix(9))) { present($0) }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
                }
                if !editorial.publishers.isEmpty {
                    SectionHeader(title: "Game Developers")
                    StorePublisherRail(publishers: editorial.publishers) { selectedPublisher = $0 }
                }
                if !recentlyUpdatedGames.isEmpty {
                    SectionHeader(title: "Recently Updated", actionTitle: "See All") { selectedShelf = .charts }
                    ForEach(recentlyUpdatedGames.prefix(6), id: \.app.bundleIdentifier) { entry in
                        let date = entry.newestVersion?.date?.formatted(date: .abbreviated, time: .omitted) ?? "date unavailable"
                        Button {
                            present(entry.app)
                        } label: {
                            StoreAppRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .storeAppActions(for: entry.app, sourceURL: entry.sources.first) { present(entry.app) }
                        .accessibilityLabel("\(entry.app.name), updated \(date)")
                    }
                }
                SectionHeader(title: "All Games")
                ForEach(games, id: \.app.bundleIdentifier) { entry in
                    Button {
                        present(entry.app)
                    } label: {
                        StoreAppRow(entry: entry)
                    }
                    .buttonStyle(.plain)
                    .storeAppActions(for: entry.app, sourceURL: entry.sources.first) { present(entry.app) }
                    .accessibilityLabel("\(entry.app.name), \(entry.app.developerName ?? "Game")")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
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
        .frame(maxHeight: .infinity, alignment: .top)
        .tracksStoreHeader($headerProgress, scrollSplit: $environment.rootScrollSplit)
        .packageImporter(isPresented: $showPackageImporter)
        .sheet(isPresented: $showAddSource) {
            SourceAddSheet()
                .kagiEnvironment()
        }
        .storeNavigation(title: "Games") {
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

    /// No game in the catalog yet: the same three beginnings, in words that
    /// say what a game source looks like.
    private var gamesEmptyState: some View {
        StoreEditorialEmptyState(
            eyebrow: "Games",
            title: sourceStore.isRefreshing
                ? "Loading sources…"
                : (!sourceStore.lastRefreshErrors.isEmpty ? "Couldn't load games" : "No games yet"),
            message: !sourceStore.lastRefreshErrors.isEmpty
                ? "No saved game catalog is available. Retry the source refresh or check your source repositories."
                : "Games come from the same feeds as apps, filtered by category. Add a source, or import a game package you already have.",
            systemImage: "gamecontroller.fill",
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
}
