//
//  GamesCatalogView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Games tab: catalog classification over the existing source data —
/// every entry whose category is games, no separate backend. Empty
/// state until sources carry games; rows open the same detail sheet
/// the rest of the store uses.
struct GamesCatalogView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selectedApp: StoreApp?

    private var games: [SourceCatalog.Entry] {
        sourceStore.catalog.entries
            .filter { $0.app.category == .games }
            .sorted {
                $0.app.name.localizedCaseInsensitiveCompare($1.app.name)
                    == .orderedAscending
            }
    }

    var body: some View {
        NavigationStack {
            navigationContent
        }
        .sheet(item: $selectedApp) { app in
            AnyView(AppDetailsView(app: app))
        }
    }

    /// The navigation container hosts an erased page root. Pull-to-refresh
    /// lives on the individual scrolling branch, outside the toolbar graph.
    private var navigationContent: AnyView {
        AnyView(
            ZStack {
                screenBackground()
                content
            }
            .navigationTitle("Games")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await sourceStore.refreshAll() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(sourceStore.isRefreshing)
                }
            }
        )
    }

    @ViewBuilder
    private var content: some View {
        if games.isEmpty {
            ScrollView {
                EmptyStateView(
                    icon: "gamecontroller",
                    title: sourceStore.isRefreshing ? "Loading sources…" : "No games yet",
                    message: "Games from your sources appear here automatically. Add a source feed, then refresh."
                )
                .padding(.top, 60)
            }
            .refreshable { await sourceStore.refreshAll() }
        } else {
            ScrollView {
                // Same rows, different density: grid on regular
                // width, stack on compact — one responsive feature.
                if sizeClass == .regular {
                    AdaptiveGridLayout(minimumItemWidth: 240) {
                        ForEach(games, id: \.app.bundleIdentifier) { entry in
                            gameButton(entry)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 24)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(games, id: \.app.bundleIdentifier) { entry in
                            gameButton(entry)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 24)
                }
            }
            .refreshable { await sourceStore.refreshAll() }
        }
    }

    private func gameButton(_ entry: SourceCatalog.Entry) -> some View {
        Button {
            selectedApp = entry.app
        } label: {
            StoreAppRow(entry: entry)
        }
        .buttonStyle(.plain)
    }
}
