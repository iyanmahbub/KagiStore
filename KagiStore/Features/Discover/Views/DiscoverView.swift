// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI

/// Discover domain entry point.
public enum DiscoverFeature {}

/// The repository storefront, its source tools, and the combined news feed.
struct DiscoverView: View {
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoNews.date, order: .reverse) private var cachedNews: [StoredRepoNews]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @State private var searchText = ""
    @State private var selectedCategory: DiscoverCategory = .all
    @State private var selectedSourceID: UUID?
    @State private var showingAddSource = false
    @State private var selectedApp: GroupedAppListing?
    @State private var isRefreshing = false
    @State private var refreshMessage: String?
    @State private var showingSources = false
    @AppStorage("floatingActionDestination")
    private var floatingActionRawValue = FloatingActionDestination.search.rawValue

    private var updateBundleIdentifiers: Set<String> {
        let candidateApps = cachedApps.filter { app in
            selectedSourceID.map { app.sourceID == $0 } ?? true
        }
        return Set(libraryApps.compactMap { app -> String? in
            let baseID = app.bundleIdentifier.components(separatedBy: ".clone.").first ?? app.bundleIdentifier
            let normalizedID = baseID.lowercased()
            let hasUpdate = candidateApps.contains { candidate in
                candidate.bundleIdentifier.lowercased() == normalizedID
                    && PreSignValidator.compareVersions(app.version, isLessThan: candidate.version)
            }
            return hasUpdate ? normalizedID : nil
        })
    }

    private var appGroups: [GroupedAppListing] {
        let visiblePackages = cachedApps.filter { app in
            selectedSourceID.map { app.sourceID == $0 } ?? true
        }
        let packages = visiblePackages.map {
            AppPackage(
                id: $0.id,
                name: $0.name,
                bundleIdentifier: $0.bundleIdentifier,
                version: $0.version,
                downloadURL: $0.downloadURL,
                iconURL: $0.iconURL,
                sourceID: $0.sourceID
            )
        }
        let latestDates = Dictionary(grouping: visiblePackages, by: { $0.bundleIdentifier.lowercased() })
            .mapValues { $0.map(\.updatedAt).max() ?? .distantPast }
        let updates = updateBundleIdentifiers
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return SourceFeedParser().groupAppsByBundleID(packages).filter { group in
            let title = group.apps.first?.name ?? group.bundleIdentifier
            let matchesSearch = query.isEmpty
                || title.localizedCaseInsensitiveContains(query)
                || group.bundleIdentifier.localizedCaseInsensitiveContains(query)
            let matchesCategory = selectedCategory == .updates
                ? updates.contains(group.bundleIdentifier)
                : selectedCategory.matches(name: title, bundleIdentifier: group.bundleIdentifier)
            return matchesSearch && matchesCategory
        }.sorted {
            (latestDates[$0.bundleIdentifier] ?? .distantPast)
                > (latestDates[$1.bundleIdentifier] ?? .distantPast)
        }
    }

    var body: some View {
        ScrollView {
            TabBarScrollMarker()
            VStack(alignment: .leading, spacing: 24) {
                DiscoverHeroCarousel(
                    listings: Array(appGroups.prefix(5)),
                    sources: sources,
                    manager: container.downloads,
                    selection: $selectedApp
                )
                DiscoverNewsStrip(items: cachedNews)
                catalogSummary
                DiscoverFiltersBar(
                    sources: sources,
                    updateCount: updateBundleIdentifiers.count,
                    category: $selectedCategory,
                    sourceID: $selectedSourceID
                )
                DiscoverAppListingSection(
                    title: "New & Updated",
                    apps: Array(appGroups.prefix(8)),
                    manager: container.downloads,
                    selection: $selectedApp
                )
                DiscoverAppListingSection(
                    title: "Recently Added",
                    apps: Array(appGroups.dropFirst(8).prefix(8)),
                    manager: container.downloads,
                    selection: $selectedApp
                )
                SourceListView(sources: sources, onRefresh: refreshSources)
            }
            .padding(.vertical)
        }
        .tracksTabBarScroll(for: .discover)
        .background(AppTheme.backgroundGradient.ignoresSafeArea())
        .navigationTitle("Discover")
        .searchable(text: $searchText, prompt: "Apps, sources, and bundles")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showingSources = true } label: {
                    Image(systemName: sources.isEmpty ? "tray.full" : "shippingbox")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .overlay(alignment: .bottomTrailing) {
                            Text("\(sources.count)")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(4)
                                .background(.tint, in: Circle())
                                .offset(x: 4, y: 3)
                        }
                }
                .buttonStyle(.plain)
                .background {
                    if #available(iOS 26.0, *) {
                        Circle().fill(.clear).glassEffect(.regular, in: Circle())
                    } else {
                        Circle().fill(.regularMaterial)
                    }
                }
                .overlay { Circle().strokeBorder(AppTheme.accent.opacity(0.16)) }
                .accessibilityLabel("Sources, \(sources.count) active")
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 4) {
                    Button {
                        Task { await refreshSources() }
                    } label: {
                        Image(systemName: isRefreshing ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 38, height: 38)
                            .overlay(alignment: .topTrailing) {
                                if !updateBundleIdentifiers.isEmpty {
                                    Text("\(updateBundleIdentifiers.count)")
                                        .font(.system(size: 9, weight: .bold, design: .rounded))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 2)
                                        .background(.red, in: Capsule())
                                        .offset(x: 2, y: -2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(isRefreshing)
                    .accessibilityLabel("Updates, \(updateBundleIdentifiers.count) pending")
                    if floatingActionRawValue != FloatingActionDestination.settings.rawValue {
                        ProfileAvatarButton {
                            container.tabs.settingsPresented = true
                        }
                        .padding(2)
                    }
                }
                .padding(3)
                .background {
                    if #available(iOS 26.0, *) {
                        Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
                    } else {
                        Capsule().fill(.regularMaterial)
                    }
                }
            }
        }
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(.bar, for: .navigationBar)
        .sheet(isPresented: $showingSources) {
            NavigationStack {
                SourcesRootView(container: container)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { showingSources = false }
                        }
                    }
            }
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingAddSource) {
            AddSourceSheet { name, url in
                modelContext.insert(StoredRepoSource(name: name, url: url))
                Task { await refreshSources() }
            }
        }
        .sheet(item: $selectedApp) { app in
            NavigationStack {
                AppDetailView(listing: app, container: container, manager: container.downloads)
            }
        }
        .task { seedCuratedSourcesIfNeeded() }
        .refreshable { await refreshSources() }
        .alert("Repository refresh", isPresented: Binding(
            get: { refreshMessage != nil },
            set: { if !$0 { refreshMessage = nil } }
        )) {
            Button("OK", role: .cancel) { refreshMessage = nil }
        } message: { Text(refreshMessage ?? "") }
    }

    private var catalogSummary: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles.rectangle.stack.fill")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Your app storefront")
                    .font(.subheadline.weight(.semibold))
                Text("\(appGroups.count) apps · \(sources.count) trusted source\(sources.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(
                systemName: sources.contains(where: \.isFavorite)
                    ? "heart.fill"
                    : "antenna.radiowaves.left.and.right"
            )
            .foregroundStyle(sources.contains(where: \.isFavorite) ? Color.pink : Color.secondary)
            Button {
                showingAddSource = true
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add repository source")
        }
        .padding(14)
        .crystalSurface(cornerRadius: 18, tint: AppTheme.accent)
        .padding(.horizontal)
    }

    @MainActor
    private func refreshSources() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let outcome = await SourceRefreshCoordinator().refresh(
            sources: sources,
            cachedApps: cachedApps,
            cachedNews: cachedNews,
            context: modelContext
        )
        refreshMessage = outcome.message
    }

    @MainActor
    private func seedCuratedSourcesIfNeeded() {
        guard sources.isEmpty, let url = Bundle.main.url(forResource: "CuratedRepos", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(CuratedRepositoryCatalog.self, from: data) else { return }
        for entry in catalog.repos {
            if let url = URL(string: entry.url) {
                modelContext.insert(StoredRepoSource(name: entry.name, url: url, isFavorite: entry.pinned))
            }
        }
    }
}
