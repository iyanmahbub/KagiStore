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
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selectedApp: StoreApp?
    @State private var selectedAppSourceFeedURL: URL?
    @State private var selectedShelf: StoreShelfDestination?
    @State private var selectedPublisher: SourceCatalog.Editorial.Publisher?

    private var games: [SourceCatalog.Entry] {
        sourceStore.catalog.entries(category: .games)
    }

    private var editorial: SourceCatalog.Editorial { sourceStore.catalog.editorial(category: .games) }

    private var featuredGames: [SourceCatalog.Entry] {
        editorial.featured.filter { $0.app.bundleIdentifier != editorial.hero?.entry.app.bundleIdentifier }
    }

    private var recentlyUpdatedGames: [SourceCatalog.Entry] { editorial.recent }

    var body: some View {
        VStack(spacing: 0) {
            StoreRootBar(title: "Games") {
                Button {
                    Task { await sourceStore.refreshAll() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(sourceStore.isRefreshing)
                .accessibilityLabel("Refresh")
            }

            gamesList
                .frame(maxWidth: sizeClass == .regular ? 900 : .infinity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.backdrop)
        .sheet(item: $selectedApp) { app in
            AppDetailsView(app: app, initialSourceFeedURL: selectedAppSourceFeedURL)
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
        .onChange(of: environment.pendingAppDetail) { _, identifier in
            guard identifier != nil else { return }
            schedulePendingNavigation()
        }
        .onChange(of: environment.pendingAppDetailTab) { _, _ in
            schedulePendingNavigation()
        }
        .onChange(of: sourceStore.catalogRevision) { _, _ in
            schedulePendingNavigation()
        }
    }

    private func schedulePendingNavigation() {
        Task { @MainActor in
            await Task.yield()
            guard let identifier = environment.pendingAppDetail,
                let entry = sourceStore.catalog.entry(bundleIdentifier: identifier),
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
                EmptyStateView(
                    icon: "gamecontroller",
                    title: sourceStore.isRefreshing ? "Loading sources…" : "No games yet",
                    message: "Games from your sources appear here automatically. Add a source feed, then refresh."
                )
                .padding(.top, 28)
            } else {
                if let hero = editorial.hero {
                    StoreEditorialHero(hero: hero) { present($0) }
                }
                StoreCollectionsShortcut { selectedShelf = .collections }
                if !featuredGames.isEmpty {
                    SectionHeader(title: "Featured by Sources", actionTitle: "See All") { selectedShelf = .featured }
                    StoreEditorialRail(entries: featuredGames) { present($0) }
                }
                if !editorial.publishers.isEmpty {
                    SectionHeader(title: "Game Developers")
                    StorePublisherRail(publishers: editorial.publishers) { selectedPublisher = $0 }
                }
                if !recentlyUpdatedGames.isEmpty {
                    SectionHeader(title: "Recently Updated", actionTitle: "See All") { selectedShelf = .charts }
                    ForEach(recentlyUpdatedGames.prefix(6), id: \.app.bundleIdentifier) { entry in
                        let date = entry.newestVersion?.date?.formatted(date: .abbreviated, time: .omitted) ?? "date unavailable"
                        Button { present(entry.app) } label: {
                            StoreAppRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .storeAppActions(for: entry.app, sourceURL: entry.sources.first) { present(entry.app) }
                        .accessibilityLabel("\(entry.app.name), updated \(date)")
                    }
                }
                SectionHeader(title: "All Games")
                ForEach(games, id: \.app.bundleIdentifier) { entry in
                    Button { present(entry.app) } label: {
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
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
        .refreshable { await sourceStore.refreshAll() }
    }
}
