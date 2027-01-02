//
//  TodayView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Today: the home feed — category chips, source news, and the merged
/// catalog. A native List provides a bounded UIKit-backed scrolling boundary
/// for potentially large source catalogs.
///
/// Search lives in the Search tab and nowhere else: a second field here meant
/// two places could hold a query, and the one the user typed into was not
/// always the one filtering the list.
struct TodayView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL

    @State private var headerProgress: CGFloat = 0
    @SceneStorage("store.today.category") private var storedCategory = ""
    private var selectedCategory: AppCategory? {
        get { AppCategory(rawValue: storedCategory) }
        set { storedCategory = newValue?.rawValue ?? "" }
    }
    @State private var selectedApp: StoreApp?
    @State private var selectedShelf: StoreShelfDestination?
    @State private var selectedPublisher: SourceCatalog.Editorial.Publisher?
    @State private var results: [SourceCatalog.Entry] = []
    @State private var completedResultsTaskID: String?
    @State private var showPackageImporter = false
    @State private var showAddSource = false

    private var resultsTaskID: String {
        "\(sourceStore.catalogRevision)|\(selectedCategory?.rawValue ?? "all")"
    }

    private var isBrowsing: Bool { selectedCategory == nil }

    private var isResultsPending: Bool { completedResultsTaskID != resultsTaskID }

    /// Keep a restored filter while the catalog is still loading. Once a
    /// non-empty catalog is available, discard only categories it no longer
    /// publishes so the user never gets stranded on a permanently empty view.
    private func restoreAvailableCategoryIfNeeded() {
        guard !sourceStore.catalog.entries.isEmpty,
            let selectedCategory,
            !sourceStore.catalog.availableCategories.contains(selectedCategory)
        else { return }
        storedCategory = ""
    }

    var body: some View {
        VStack(spacing: 0) {
            catalogList
                .frame(maxWidth: sizeClass == .regular ? Theme.Layout.regularContentMaximumWidth : .infinity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.backdrop)
        .sheet(item: $selectedApp) { app in
            AppDetailsView(app: app)
                .kagiEnvironment()
        }
        .sheet(item: $selectedShelf) { destination in
            StoreShelfView(destination: destination) { selectedShelf = nil }
        }
        .sheet(item: $selectedPublisher) { publisher in
            StorePublisherView(publisher: publisher) { selectedPublisher = nil }
        }
        .onChange(of: sourceStore.catalogRevision) { _, _ in
            restoreAvailableCategoryIfNeeded()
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
                browseSection
                todayEmptyState
            } else {
                if isBrowsing, let hero = sourceStore.catalog.editorial.hero {
                    StoreEditorialHero(hero: hero) { selectedApp = $0 }
                }
                browseSection
                categoryBar
                if isBrowsing {
                    if !featuredEntries.isEmpty { featuredSection }
                    if !noteworthyEntries.isEmpty { noteworthySection }
                    if !recentEntries.isEmpty { recentSection }
                    if !sourceStore.catalog.editorial.publishers.isEmpty { publisherSection }
                }
                if !newsItems.isEmpty,
                    environment.buildConfiguration.flag("SourceNews", default: true)
                {
                    newsSection
                }
                if isBrowsing, !sourceStore.catalog.availableCategories.isEmpty { categorySection }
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
        .storeNavigation(title: "Today") {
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

    /// Nothing has arrived yet: offer the three ways to begin.
    private var todayEmptyState: some View {
        StoreEditorialEmptyState(
            eyebrow: "Today",
            title: sourceStore.isRefreshing
                ? "Loading sources…"
                : (!sourceStore.lastRefreshErrors.isEmpty ? "Couldn't load your store" : "Start your store"),
            message: !sourceStore.lastRefreshErrors.isEmpty
                ? "No saved catalog is available yet. Retry the source refresh or add another source feed."
                : "Add a source feed and it merges into one catalog, deduplicated by bundle identifier. Or bring your own package from Files.",
            systemImage: "sparkles.rectangle.stack",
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

    private var browseSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            SectionHeader(title: "Browse")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.small) {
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
        Label {
            Text(LocalizedStringKey(title))
        } icon: {
            Image(systemName: icon)
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, Theme.Spacing.medium)
        .padding(.vertical, Theme.Spacing.xSmall)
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
        destination: StoreShelfDestination
    ) -> some View {
        Button {
            selectedShelf = destination
        } label: {
            shelfLabel(title, icon: icon)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("store.shelf.\(destination.rawValue)")
    }

    private var newsItems: [SourceNewsItem] {
        sourceStore.catalog.news()
    }

    private var noteworthyEntries: [SourceCatalog.Entry] {
        sourceStore.catalog.editorial.newAndNoteworthyExcludingHero
    }

    private var featuredEntries: [SourceCatalog.Entry] {
        sourceStore.catalog.editorial.featuredShelf
    }

    private var recentEntries: [SourceCatalog.Entry] {
        Array(sourceStore.catalog.editorial.recentExcludingHero.prefix(3))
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
            HStack(spacing: Theme.Spacing.small) {
                CategoryChip(
                    title: "All",
                    isSelected: selectedCategory == nil,
                    identifier: "today.category.all"
                ) {
                    storedCategory = ""
                }
                ForEach(sourceStore.catalog.availableCategories, id: \.self) { category in
                    CategoryChip(
                        title: category.displayName,
                        isSelected: selectedCategory == category,
                        identifier: "today.category.\(category.rawValue)"
                    ) {
                        storedCategory = selectedCategory == category ? "" : category.rawValue
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            SectionHeader(title: "Featured by Sources", actionTitle: "See All") { selectedShelf = .featured }
            StoreEditorialRail(entries: featuredEntries) { selectedApp = $0 }
        }
    }

    private var noteworthySection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            SectionHeader(title: "New & Noteworthy")
            Text("Featured releases from the past 30 days")
                .font(.caption)
                .foregroundStyle(Theme.secondary)
            ForEach(noteworthyEntries.prefix(3), id: \.app.bundleIdentifier) { entry in
                Button {
                    selectedApp = entry.app
                } label: {
                    StoreEditorialUpdateRow(entry: entry)
                }
                .buttonStyle(.plain)
                .storeAppActions(for: entry.app, sourceURL: entry.sources.first) { selectedApp = entry.app }
            }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            SectionHeader(title: "Recently Updated", actionTitle: "See All") { selectedShelf = .charts }
            ForEach(recentEntries, id: \.app.bundleIdentifier) { entry in
                Button {
                    selectedApp = entry.app
                } label: {
                    StoreAppRow(entry: entry)
                }
                .buttonStyle(.plain)
                .storeAppActions(for: entry.app, sourceURL: entry.sources.first) { selectedApp = entry.app }
            }
        }
    }

    private var publisherSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            SectionHeader(title: "From the Developers")
            StorePublisherRail(publishers: sourceStore.catalog.editorial.publishers) { selectedPublisher = $0 }
        }
    }

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            SectionHeader(title: "Explore Categories", actionTitle: "See All") { selectedShelf = .categories }
            AdaptiveGridLayout {
                ForEach(sourceStore.catalog.availableCategories.prefix(4), id: \.self) { category in
                    StoreCategoryTile(category: category, count: sourceStore.catalog.entries(category: category).count) {
                        storedCategory = category.rawValue
                    }
                }
            }
        }
    }

    private var newsSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            SectionHeader(title: "From your sources")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.medium) {
                    ForEach(newsItems.prefix(8), id: \.self) { item in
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
