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
    @Environment(\.horizontalSizeClass) private var sizeClass
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var environment: AppEnvironment

    @State private var searchText = ""
    @State private var selectedCategory: AppCategory?
    @State private var showSourceSheet = false
    @State private var selectedApp: StoreApp?

    private var results: [SourceCatalog.Entry] {
        let base =
            searchText.isEmpty
            ? sourceStore.catalog.entries
            : sourceStore.catalog.search(searchText)
        guard let selectedCategory else { return base }
        return base.filter { $0.app.category == selectedCategory }
    }

    var body: some View {
        NavigationStack {
            navigationContent
        }
        .sheet(isPresented: $showSourceSheet) {
            AnyView(
                SourcesView()
                    // Side-panel width on iPad, full width on iPhone.
                    .frame(maxWidth: sizeClass == .regular ? 480 : .infinity)
            )
        }
        .sheet(item: $selectedApp) { app in
            AnyView(AppDetailsView(app: app))
        }
    }

    /// Keep the navigation container's root type erased. Toolbar
    /// preferences stay inside this page boundary; pull-to-refresh is
    /// attached to its ScrollView rather than the toolbar-bearing root.
    private var navigationContent: AnyView {
        AnyView(
            content
                .screenBackground()
                .navigationTitle("Today")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSourceSheet = true
                    } label: {
                        Label("Sources", systemImage: "square.stack.3d.up")
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        environment.profileRequest = ProfileSheetRequest(target: .hub)
                    } label: {
                        Label("Profile", systemImage: "person.crop.circle")
                    }
                    .accessibilityIdentifier("profile.open")
                }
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
        ScrollView {
            LazyVStack(spacing: 16) {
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
                        shelfLink("Categories", icon: "square.grid.3x3") {
                            CategoriesView()
                        }
                        shelfLink("Charts", icon: "chart.bar") {
                            ChartsView()
                        }
                        shelfLink("Collections", icon: "rectangle.stack") {
                            CollectionsView()
                        }
                        shelfLink("Featured", icon: "star") {
                            FeaturedView()
                        }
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

    private func shelfLink<Destination: View>(
        _ title: String,
        icon: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            AnyView(destination())
        } label: {
            shelfLabel(title, icon: icon)
        }
        .buttonStyle(.plain)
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
                    ForEach(
                        AppCategory.allCases.filter { category in
                            sourceStore.catalog.entries.contains { $0.app.category == category }
                        }, id: \.self
                    ) { category in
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
