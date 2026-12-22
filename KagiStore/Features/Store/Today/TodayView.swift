//
//  TodayView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Today: the home feed — inline search, category chips, source news,
/// and the merged catalog. The Apps and Games tabs carry the dedicated
/// browse surfaces; this screen keeps the feed it always had.
struct TodayView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var environment: AppEnvironment

    @State private var searchText = ""
    @State private var selectedCategory: AppCategory?
    @State private var selectedApp: StoreApp?
    @State private var selectedShelf: ShelfDestination?
    @State private var results: [SourceCatalog.Entry] = []

    private var resultsTaskID: String {
        "\(sourceStore.catalogRevision)|\(selectedCategory?.rawValue ?? "all")|\(searchText)"
    }

    private enum ShelfDestination: String, Identifiable {
        case categories
        case charts
        case collections
        case featured

        var id: String { rawValue }
    }

    var body: some View {
        navigationContent
        .sheet(item: $selectedApp) { app in
            AnyView(AppDetailsView(app: app))
        }
        .sheet(item: $selectedShelf) { destination in
            shelfDestination(destination)
        }
        .task(id: resultsTaskID) {
            let snapshot = sourceStore.catalog
            let matching = await SourceCatalogSearchService.shared.search(
                catalog: snapshot,
                query: searchText,
                category: selectedCategory)
            guard !Task.isCancelled else { return }
            results = matching
        }
    }

    /// Shared tab header, with refresh retained as a tab-specific action.
    private var navigationContent: AnyView {
        AnyView(
            ZStack {
                screenBackground()
                VStack(spacing: 0) {
                    StoreRootBar(title: "Today") {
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
        ScrollView {
            LazyVStack(spacing: 16) {
                SourceRefreshBanner()
                SearchBarView(
                    text: $searchText,
                    placeholder: "Search apps and developers")
                browseSection
                if sourceStore.catalog.entries.isEmpty {
                    EmptyStateView(
                        icon: "square.stack.3d.up.slash",
                        title: sourceStore.isRefreshing ? "Loading sources…" : "No sources yet",
                        message:
                            "Add a source feed to start browsing. Your sources merge into one catalog, deduplicated by bundle identifier.")
                } else {
                    categoryBar
                    if !newsItems.isEmpty, searchText.isEmpty,
                        environment.buildConfiguration.flag(
                            "SourceNews",
                            default: true)
                    {
                        newsSection
                    }
                    ForEach(results, id: \.app.bundleIdentifier) { entry in
                        Button {
                            selectedApp = entry.app
                        } label: {
                            StoreAppRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
        .refreshable {
            await sourceStore.refreshAll()
            libraryStore.checkForUpdates(
                catalog: sourceStore.catalog,
                hasUsableIdentity: environment.signingStore.hasUsableIdentity)
        }
    }

    /// Shelf destinations — the browse entry points every catalog
    /// surface hangs off, visible even before sources arrive. Apps and
    /// Games are root tabs now, so their chips switch tabs through the
    /// shell's route plumbing instead of pushing a second navigation
    /// stack on top of this feed.
    private var browseSection: AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Browse")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        shelfRoute("Apps", icon: "square.grid.2x2", route: .apps)
                        shelfRoute("Games", icon: "gamecontroller", route: .games)
                        shelfLink("Categories", icon: "square.grid.3x3", destination: .categories)
                        shelfLink("Charts", icon: "chart.bar", destination: .charts)
                        shelfLink("Collections", icon: "rectangle.stack", destination: .collections)
                        shelfLink("Featured", icon: "star", destination: .featured)
                    }
                    .padding(.vertical, 4)
                }
            }
        )
    }

    private func shelfLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.cardBackground, in: Capsule())
            .foregroundStyle(Theme.accent)
    }

    private func shelfRoute(
        _ title: String,
        icon: String,
        route: AppRoute
    ) -> some View {
        Button {
            environment.pendingRoute = route
        } label: {
            shelfLabel(title, icon: icon)
        }
        .buttonStyle(.plain)
    }

    private func shelfLink(
        _ title: String,
        icon: String,
        destination: ShelfDestination
    ) -> some View {
        Button {
            selectedShelf = destination
        } label: {
            shelfLabel(title, icon: icon)
        }
        .buttonStyle(.plain)
    }

    private func shelfDestination(_ destination: ShelfDestination) -> AnyView {
        let title: String
        let page: AnyView
        switch destination {
        case .categories:
            title = "Categories"
            page = AnyView(CategoriesView())
        case .charts:
            title = "Charts"
            page = AnyView(ChartsView())
        case .collections:
            title = "Collections"
            page = AnyView(CollectionsView())
        case .featured:
            title = "Featured"
            page = AnyView(FeaturedView())
        }
        return AnyView(
            VStack(spacing: 0) {
                HStack {
                    Text(title)
                        .font(.headline)
                    Spacer()
                    Button("Done") { selectedShelf = nil }
                }
                .padding()
                Divider()
                page
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        )
    }

    private var newsItems: [SourceNewsItem] {
        sourceStore.catalog.news()
    }

    private var categoryBar: AnyView {
        AnyView(
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    CategoryChip(title: "All", isSelected: selectedCategory == nil) {
                        selectedCategory = nil
                    }
                    ForEach(sourceStore.catalog.availableCategories, id: \.self) { category in
                        CategoryChip(
                            title: category.displayName,
                            isSelected: selectedCategory == category
                        ) {
                            selectedCategory = selectedCategory == category ? nil : category
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        )
    }

    private var newsSection: AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "From your sources")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(newsItems.prefix(8)) { item in
                            NewsCard(item: item)
                        }
                    }
                }
            }
        )
    }
}

private struct NewsCard: View {
    let item: SourceNewsItem

    var body: some View {
        AnyView(
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                if let caption = item.caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                if let date = item.date {
                    Text(Theme.shortDate(date))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 240, alignment: .leading)
            .cardStyle()
        )
    }
}
