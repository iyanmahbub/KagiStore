import SwiftUI
import KagiStoreKit

/// The storefront: search, categories, and the merged catalog.
struct DiscoverView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadStore: DownloadStore

    @State private var searchText = ""
    @State private var selectedCategory: AppCategory?
    @State private var showSourceSheet = false
    @State private var selectedApp: StoreApp?

    private var results: [SourceCatalog.Entry] {
        let base = searchText.isEmpty
            ? sourceStore.catalog.entries
            : sourceStore.catalog.search(searchText)
        guard let selectedCategory else { return base }
        return base.filter { $0.app.category == selectedCategory }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                screenBackground()
                content
            }
            .navigationTitle("Discover")
            .searchable(text: $searchText, prompt: "Search apps and developers")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSourceSheet = true
                    } label: {
                        Label("Sources", systemImage: "square.stack.3d.up")
                    }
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
            .sheet(isPresented: $showSourceSheet) {
                SourcesView()
            }
            .sheet(item: $selectedApp) { app in
                AppDetailView(app: app)
            }
            .refreshable {
                await sourceStore.refreshAll()
                libraryStore.checkForUpdates(catalog: sourceStore.catalog)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if sourceStore.catalog.entries.isEmpty {
            EmptyStateView(
                icon: "square.stack.3d.up.slash",
                title: sourceStore.isRefreshing ? "Loading sources…" : "No sources yet",
                message: "Add a source feed to start browsing. Your sources merge into one catalog, deduplicated by bundle identifier.")
        } else {
            ScrollView {
                LazyVStack(spacing: 16) {
                    categoryBar
                    if !newsItems.isEmpty, searchText.isEmpty {
                        newsSection
                    }
                    ForEach(results, id: \.app.bundleIdentifier) { entry in
                        Button {
                            selectedApp = entry.app
                        } label: {
                            DiscoverAppRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
        }
    }

    private var newsItems: [SourceNewsItem] {
        sourceStore.catalog.news()
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                CategoryChip(title: "All", isSelected: selectedCategory == nil) {
                    selectedCategory = nil
                }
                ForEach(AppCategory.allCases.filter { category in
                    sourceStore.catalog.entries.contains { $0.app.category == category }
                }, id: \.self) { category in
                    CategoryChip(title: category.displayName,
                                 isSelected: selectedCategory == category) {
                        selectedCategory = selectedCategory == category ? nil : category
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var newsSection: some View {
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
    }
}

private struct CategoryChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected ? Theme.accent : Theme.cardBackground,
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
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
