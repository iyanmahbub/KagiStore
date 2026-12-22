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
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selectedApp: StoreApp?

    private var games: [SourceCatalog.Entry] {
        sourceStore.catalog.entries(category: .games)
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
            AppDetailsView(app: app)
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
                ForEach(games, id: \.app.bundleIdentifier) { entry in
                    Button {
                        selectedApp = entry.app
                    } label: {
                        StoreAppRow(entry: entry)
                    }
                    .buttonStyle(.plain)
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
