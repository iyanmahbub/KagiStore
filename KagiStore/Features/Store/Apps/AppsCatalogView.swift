//
//  AppsCatalogView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Apps tab: the merged catalog with inline search, category chips, and
/// per-app details. A native List provides bounded, virtualized rows on
/// both iPhone and iPad.
struct AppsCatalogView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var searchText = ""
    @State private var selectedCategory: AppCategory?
    @State private var selectedApp: StoreApp?
    @State private var selectedAppSourceFeedURL: URL?
    @State private var showSourceSheet = false
    @State private var results: [SourceCatalog.Entry] = []

    private var resultsTaskID: String {
        "\(sourceStore.catalogRevision)|\(selectedCategory?.rawValue ?? "all")|\(searchText)"
    }

    var body: some View {
        VStack(spacing: 0) {
            StoreRootBar(title: "Apps", sourceSheetPresented: $showSourceSheet) {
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
            AppDetailsView(app: app, initialSourceFeedURL: selectedAppSourceFeedURL)
        }
        .onChange(of: selectedApp) { _, app in
            if app == nil { selectedAppSourceFeedURL = nil }
        }
        .onAppear(perform: schedulePendingNavigation)
        .onChange(of: environment.pendingSourcesOpen) { _, open in
            guard open else { return }
            schedulePendingNavigation()
        }
        .onChange(of: environment.pendingAppDetail) { _, identifier in
            guard identifier != nil else { return }
            schedulePendingNavigation()
        }
        .onChange(of: environment.pendingAppSourceURL) { _, _ in
            schedulePendingNavigation()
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

            if sourceStore.catalog.entries.isEmpty {
                EmptyStateView(
                    icon: "square.grid.2x2",
                    title: sourceStore.isRefreshing ? "Loading sources…" : "No apps yet",
                    message:
                        "Add a source feed to start browsing. Your sources merge into one catalog, deduplicated by bundle identifier.")
                    .padding(.top, 28)
            } else {
                categoryBar
                ForEach(results, id: \.app.bundleIdentifier) { entry in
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
        .refreshable { await sourceStore.refreshAll() }
    }

    /// A deep link can arrive before this tab has ever been shown, so pending
    /// source and app-detail routes are checked on appear as well as on change.
    private func schedulePendingNavigation() {
        Task { @MainActor in
            await Task.yield()
            if environment.pendingSourcesOpen {
                environment.pendingSourcesOpen = false
                showSourceSheet = true
            }
            if let identifier = environment.pendingAppDetail {
                environment.pendingAppDetail = nil
                let sourceURL = environment.pendingAppSourceURL
                environment.pendingAppSourceURL = nil
                presentDetail(identifier, sourceFeedURL: sourceURL)
            }
        }
    }

    private func presentDetail(_ bundleIdentifier: String, sourceFeedURL: URL? = nil) {
        guard let entry = sourceStore.catalog.entries.first(where: {
            $0.app.bundleIdentifier == bundleIdentifier
        }) else { return }
        selectedAppSourceFeedURL = sourceFeedURL
        selectedApp = entry.app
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
}
