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

    private var games: [SourceCatalog.Entry] {
        sourceStore.catalog.entries(category: .games)
    }

    private var featuredGames: [SourceCatalog.Entry] {
        games.filter { $0.app.featured == true }
    }

    private var recentlyUpdatedGames: [SourceCatalog.Entry] {
        games.filter { $0.newestVersion?.date != nil }
            .sorted {
                let lhs = $0.newestVersion?.date ?? .distantPast
                let rhs = $1.newestVersion?.date ?? .distantPast
                if lhs != rhs { return lhs > rhs }
                return $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending
            }
    }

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
        .onChange(of: selectedApp) { _, app in
            if app == nil { selectedAppSourceFeedURL = nil }
        }
        .onAppear(perform: schedulePendingNavigation)
        .onChange(of: environment.pendingAppDetail) { _, identifier in
            guard identifier != nil else { return }
            schedulePendingNavigation()
        }
        .onChange(of: sourceStore.catalogRevision) { _, _ in
            schedulePendingNavigation()
        }
    }

    private func schedulePendingNavigation() {
        Task { @MainActor in
            await Task.yield()
            guard let identifier = environment.pendingAppDetail else { return }
            guard let entry = sourceStore.catalog.entry(bundleIdentifier: identifier),
                entry.app.category == .games
            else { return }
            selectedAppSourceFeedURL = environment.pendingAppSourceURL
            selectedApp = entry.app
            environment.pendingAppDetail = nil
            environment.pendingAppSourceURL = nil
        }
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
                if !featuredGames.isEmpty {
                    SectionHeader(title: "Featured by Sources")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(featuredGames, id: \.app.bundleIdentifier) { entry in
                                Button {
                                    selectedAppSourceFeedURL = nil
                                    selectedApp = entry.app
                                } label: {
                                    HStack(spacing: 10) {
                                        AppIconView(url: entry.app.iconURL, size: 54)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(entry.app.name)
                                                .font(.subheadline.weight(.semibold))
                                                .lineLimit(1)
                                            Text(entry.app.subtitle ?? entry.app.developerName ?? "Featured game")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                    }
                                    .padding(10)
                                    .frame(width: 250, alignment: .leading)
                                    .cardStyle()
                                }
                                .buttonStyle(.plain)
                                .storeAppActions(for: entry.app, sourceURL: entry.sources.first) {
                                    selectedAppSourceFeedURL = nil
                                    selectedApp = entry.app
                                }
                            }
                        }
                    }
                }
                if !recentlyUpdatedGames.isEmpty {
                    SectionHeader(title: "Recently Updated")
                    ForEach(recentlyUpdatedGames.prefix(6), id: \.app.bundleIdentifier) { entry in
                        Button {
                            selectedAppSourceFeedURL = nil
                            selectedApp = entry.app
                        } label: {
                            StoreAppRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .storeAppActions(for: entry.app, sourceURL: entry.sources.first) {
                            selectedAppSourceFeedURL = nil
                            selectedApp = entry.app
                        }
                        .accessibilityLabel("\(entry.app.name), updated \(entry.newestVersion?.date?.formatted(date: .abbreviated, time: .omitted) ?? "date unavailable")")
                    }
                }
                SectionHeader(title: "All Games")
                ForEach(games, id: \.app.bundleIdentifier) { entry in
                    Button {
                        selectedAppSourceFeedURL = nil
                        selectedApp = entry.app
                    } label: {
                        StoreAppRow(entry: entry)
                    }
                    .buttonStyle(.plain)
                    .storeAppActions(for: entry.app, sourceURL: entry.sources.first) {
                        selectedAppSourceFeedURL = nil
                        selectedApp = entry.app
                    }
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
