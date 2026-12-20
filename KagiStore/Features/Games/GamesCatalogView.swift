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

    private var refreshAction: some View {
        HStack {
            Spacer()
            Button {
                Task { await sourceStore.refreshAll() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(sourceStore.isRefreshing)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                screenBackground()
                content
            }
            .navigationTitle("Games")
            .sheet(item: $selectedApp) { app in
                AppDetailsView(app: app)
            }
            .refreshable {
                await sourceStore.refreshAll()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if games.isEmpty {
            ScrollView {
                VStack(spacing: 16) {
                    refreshAction
                    EmptyStateView(
                        icon: "gamecontroller",
                        title: sourceStore.isRefreshing ? "Loading sources…" : "No games yet",
                        message: "Games from your sources appear here automatically. Add a source feed, then refresh.")
                        .padding(.top, 60)
                }
                .padding(.horizontal)
            }
        } else {
            ScrollView {
                // Same rows, different density: grid on regular
                // width, stack on compact — no feature fork.
                if sizeClass == .regular {
                    VStack(spacing: 16) {
                        refreshAction
                        AdaptiveGridLayout(minimumItemWidth: 240) {
                            ForEach(games, id: \.app.bundleIdentifier) { entry in
                                gameButton(entry)
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 24)
                } else {
                    LazyVStack(spacing: 12) {
                        refreshAction
                        ForEach(games, id: \.app.bundleIdentifier) { entry in
                            gameButton(entry)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 24)
                }
            }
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
