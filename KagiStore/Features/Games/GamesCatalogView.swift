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
        sourceStore.catalog.entries(category: .games)
    }

    var body: some View {
        navigationContent
        .sheet(item: $selectedApp) { app in
            AnyView(AppDetailsView(app: app))
        }
    }

    /// Shared root controls plus the Games-specific refresh action.
    private var navigationContent: AnyView {
        AnyView(
            ZStack {
                screenBackground()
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
                    content
                }
            }
        )
    }

    @ViewBuilder
    private var content: some View {
        if games.isEmpty {
            ScrollView {
                SourceRefreshBanner()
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
                SourceRefreshBanner()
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
