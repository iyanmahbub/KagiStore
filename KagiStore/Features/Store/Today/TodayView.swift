//
//  TodayView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Today: the home feed — inline search, category chips, source news,
/// and the merged catalog. A native List provides a bounded UIKit-backed
/// scrolling boundary for potentially large source catalogs.
struct TodayView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL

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

            catalogList
                .frame(maxWidth: sizeClass == .regular ? 900 : .infinity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.backdrop)
        .sheet(item: $selectedApp) { app in
            AppDetailsView(app: app)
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

    private var catalogList: some View {
        List {
            SourceRefreshBanner()
            SearchBarView(text: $searchText, placeholder: "Search apps and developers")
            browseSection

            if sourceStore.catalog.entries.isEmpty {
                EmptyStateView(
                    icon: "square.stack.3d.up.slash",
                    title: sourceStore.isRefreshing ? "Loading sources…" : "No sources yet",
                    message:
                        "Add a source feed to start browsing. Your sources merge into one catalog, deduplicated by bundle identifier.")
                    .padding(.top, 28)
            } else {
                categoryBar
                if searchText.isEmpty, selectedCategory == nil,
                    !sourceStore.catalog.featuredEntries().isEmpty
                {
                    featuredSection
                }
                if !newsItems.isEmpty, searchText.isEmpty,
                    environment.buildConfiguration.flag("SourceNews", default: true)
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
                    .storeAppActions(for: entry.app, sourceURL: entry.sources.first) {
                        selectedApp = entry.app
                    }
                    .accessibilityLabel("\(entry.app.name), \(entry.app.developerName ?? "App")")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
        .refreshable {
            await sourceStore.refreshAll()
            libraryStore.checkForUpdates(catalog: sourceStore.catalog)
        }
    }

    private var browseSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Browse")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    shelfRoute("Apps", icon: "square.grid.2x2", route: .apps)
                    shelfRoute("Games", icon: "gamecontroller", route: .games)
                    shelfLink("Categories", icon: "square.grid.3x3", destination: .categories)
                    shelfLink("Recently Updated", icon: "clock.arrow.circlepath", destination: .charts)
                    shelfLink("Collections", icon: "rectangle.stack", destination: .collections)
                    shelfLink("Featured", icon: "star", destination: .featured)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func shelfLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.cardBackground, in: Capsule())
            .foregroundStyle(Theme.accent)
    }

    private func shelfRoute(_ title: String, icon: String, route: AppRoute) -> some View {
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

    @ViewBuilder
    private func shelfDestination(_ destination: ShelfDestination) -> some View {
        NavigationStack {
            shelfPage(destination)
                .navigationTitle(destinationTitle(destination))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { selectedShelf = nil }
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }

    private func destinationTitle(_ destination: ShelfDestination) -> String {
        switch destination {
        case .categories: "Categories"
        case .charts: "Recently Updated"
        case .collections: "Collections"
        case .featured: "Featured"
        }
    }

    @ViewBuilder
    private func shelfPage(_ destination: ShelfDestination) -> some View {
        switch destination {
        case .categories: CategoriesView()
        case .charts: ChartsView()
        case .collections: CollectionsView()
        case .featured: FeaturedView()
        }
    }

    private var newsItems: [SourceNewsItem] {
        sourceStore.catalog.news()
    }

    private func canOpen(_ item: SourceNewsItem) -> Bool {
        if let identifier = item.appIdentifier,
            sourceStore.catalog.entry(bundleIdentifier: identifier) != nil
        {
            return true
        }
        return item.url != nil
    }

    private func openNews(_ item: SourceNewsItem) {
        if let identifier = item.appIdentifier,
            let entry = sourceStore.catalog.entry(bundleIdentifier: identifier)
        {
            selectedApp = entry.app
        } else if let url = item.url {
            openURL(url)
        }
    }

    private var categoryBar: some View {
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
    }

    private var featuredSection: some View {
        let entries = sourceStore.catalog.featuredEntries()
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Featured by Sources")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(entries, id: \.app.bundleIdentifier) { entry in
                        Button {
                            selectedApp = entry.app
                        } label: {
                            FeaturedAppCard(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .storeAppActions(for: entry.app, sourceURL: entry.sources.first) {
                            selectedApp = entry.app
                        }
                        .accessibilityLabel("Featured app: \(entry.app.name)")
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var newsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "From your sources")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(newsItems.prefix(8)) { item in
                        if canOpen(item) {
                            Button {
                                openNews(item)
                            } label: {
                                NewsCard(item: item)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens the related app or source article")
                        } else {
                            NewsCard(item: item)
                        }
                    }
                }
            }
        }
    }
}

private struct FeaturedAppCard: View {
    let entry: SourceCatalog.Entry

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(url: entry.app.iconURL, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.app.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(entry.app.subtitle ?? entry.app.developerName ?? entry.app.category.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Spacing.compactCard)
        .frame(width: 260, alignment: .leading)
        .background(
            Theme.cardBackground,
            in: RoundedRectangle(
                cornerRadius: Theme.Radius.featured,
                style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct NewsCard: View {
    let item: SourceNewsItem

    var body: some View {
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
    }
}
