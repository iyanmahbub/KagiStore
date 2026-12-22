//
//  AppsCatalogView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Apps tab: the store browse — the merged catalog with inline
/// search, category chips, and per-app details. Source management
/// hangs off this bar, and deep links for an app detail or the
/// sources screen land here.
struct AppsCatalogView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.horizontalSizeClass) private var sizeClass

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
        navigationContent
        .sheet(isPresented: $showSourceSheet) {
            AnyView(
                SourcesView()
                    // A width cap turns the sheet into a side panel
                    // on iPad instead of a full-screen modal.
                    .frame(maxWidth: sizeClass == .regular ? 480 : .infinity)
            )
        }
        .sheet(item: $selectedApp) { app in
            AnyView(AppDetailsView(app: app))
        }
        .onAppear {
            schedulePendingNavigation()
        }
        .onChange(of: environment.pendingSourcesOpen) { _, open in
            guard open else { return }
            schedulePendingNavigation()
        }
        .onChange(of: environment.pendingAppDetail) { _, identifier in
            guard identifier != nil else { return }
            schedulePendingNavigation()
        }
    }

    /// Explicit tab header avoids propagating navigation toolbar
    /// preferences into the root tab controller's view graph.
    private var navigationContent: AnyView {
        AnyView(
            ZStack {
                screenBackground()
                VStack(spacing: 0) {
                    HStack(spacing: 18) {
                        Text("Apps")
                            .font(.largeTitle.weight(.bold))
                        Spacer(minLength: 0)
                        Button {
                            showSourceSheet = true
                        } label: {
                            Image(systemName: "square.stack.3d.up")
                        }
                        .accessibilityLabel("Sources")
                        Button {
                            Task { await sourceStore.refreshAll() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(sourceStore.isRefreshing)
                        .accessibilityLabel("Refresh")
                    }
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                    content
                }
            }
        )
    }

    /// A deep link can arrive before this tab has ever been shown, so
    /// the flags are checked on appear as well as on change.
    private func schedulePendingNavigation() {
        Task { @MainActor in
            // App-detail and source requests can arrive with a deep link
            // while the tab host is changing selection. Apply them after
            // that SwiftUI update pass, not from its onChange callback.
            await Task.yield()
            if environment.pendingSourcesOpen {
                environment.pendingSourcesOpen = false
                showSourceSheet = true
            }
            if let identifier = environment.pendingAppDetail {
                environment.pendingAppDetail = nil
                presentDetail(identifier)
            }
        }
    }

    private func presentDetail(_ bundleIdentifier: String) {
        guard
            let entry = sourceStore.catalog.entries.first(where: {
                $0.app.bundleIdentifier == bundleIdentifier
            })
        else { return }
        selectedApp = entry.app
    }

    @ViewBuilder
    private var content: some View {
        if sourceStore.catalog.entries.isEmpty {
            ScrollView {
                VStack(spacing: 16) {
                    SearchBarView(
                        text: $searchText,
                        placeholder: "Search apps and developers")
                    EmptyStateView(
                        icon: "square.grid.2x2",
                        title: sourceStore.isRefreshing ? "Loading sources…" : "No apps yet",
                        message:
                            "Add a source feed to start browsing. Your sources merge into one catalog, deduplicated by bundle identifier."
                    )
                    .padding(.top, 60)
                }
                .padding(.horizontal)
            }
            .refreshable { await sourceStore.refreshAll() }
        } else {
            ScrollView {
                // Same rows, different density: a reflowing grid on
                // regular-width (iPad), the stack on compact.
                if sizeClass == .regular {
                    VStack(spacing: 16) {
                        SearchBarView(
                            text: $searchText,
                            placeholder: "Search apps and developers")
                        categoryBar
                        AdaptiveGridLayout(minimumItemWidth: 240) {
                            ForEach(results, id: \.app.bundleIdentifier) { entry in
                                appButton(entry)
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 24)
                } else {
                    LazyVStack(spacing: 16) {
                        SearchBarView(
                            text: $searchText,
                            placeholder: "Search apps and developers")
                        categoryBar
                        ForEach(results, id: \.app.bundleIdentifier) { entry in
                            appButton(entry)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 24)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .refreshable { await sourceStore.refreshAll() }
        }
    }

    private func appButton(_ entry: SourceCatalog.Entry) -> some View {
        Button {
            selectedApp = entry.app
        } label: {
            StoreAppRow(entry: entry)
        }
        .buttonStyle(.plain)
    }

    private var categoryBar: some View {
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
    }
}
