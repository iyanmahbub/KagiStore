// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Network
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
    @State private var searchText = ""
    @State private var showingAddSource = false
    @State private var selectedApp: GroupedAppListing?
    @State private var isRefreshing = false
    @State private var refreshMessage: String?

    private var appGroups: [GroupedAppListing] {
        let packages = cachedApps.map {
            AppPackage(id: $0.id,
                       name: $0.name,
                       bundleIdentifier: $0.bundleIdentifier,
                       version: $0.version,
                       downloadURL: $0.downloadURL,
                       sourceID: $0.sourceID)
        }
        return SourceFeedParser().groupAppsByBundleID(packages).filter { group in
            searchText.isEmpty || group.apps.first?
                .name.localizedCaseInsensitiveContains(searchText) == true || group.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                catalogSummary
                featuredSection
                appSection(title: "New & Updated", apps: Array(appGroups.prefix(8)))
                appSection(title: "Recently Added", apps: Array(appGroups.suffix(8).reversed()))
                categorySection
                NewsFeedView(items: cachedNews)
                SourceListView(sources: sources, onRefresh: refreshSources)
            }
            .padding(.vertical)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Discover")
        .searchable(text: $searchText, prompt: "Apps, sources, and bundles")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingAddSource = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add repository source")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await refreshSources() } } label: {
                    if isRefreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(isRefreshing || sources.isEmpty)
                .accessibilityLabel("Refresh repository sources")
            }
        }
        .sheet(isPresented: $showingAddSource) {
            AddSourceSheet { name, url in
                modelContext.insert(StoredRepoSource(name: name, url: url))
                Task { await refreshSources() }
            }
        }
        .sheet(item: $selectedApp) { app in
            NavigationStack { AppDetailView(listing: app, manager: container.downloads) }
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
            Image(systemName: sources.contains(where: \.isFavorite) ? "heart.fill" : "antenna.radiowaves.left.and.right")
                .foregroundStyle(sources.contains(where: \.isFavorite) ? Color.pink : Color.secondary)
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal)
    }

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Featured").font(.title2.bold()).padding(.horizontal)
            if !appGroups.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(appGroups.prefix(5))) { featured in
                            Button { selectedApp = featured } label: {
                                VStack(alignment: .leading, spacing: 10) {
                                    Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(.white)
                                    Text(featured.apps.first?.name ?? featured.bundleIdentifier).font(.title.bold())
                                    Text(featured.availabilityDescription)
                                        .font(.subheadline).foregroundStyle(.white.opacity(0.85))
                                }
                                .foregroundStyle(.white)
                                .frame(width: 290, minHeight: 150, alignment: .leading)
                                .padding(20)
                                .background(LinearGradient(colors: [.indigo, .blue, .teal], startPoint: .topLeading, endPoint: .bottomTrailing),
                                                           in: RoundedRectangle(cornerRadius: 24))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            } else {
                ContentUnavailableView("Your storefront starts here",
                                       systemImage: "sparkles.rectangle.stack",
                                       description: Text("Add a repository to discover apps, updates, and release news."))
                    .padding(.horizontal)
            }
        }
    }

    private func appSection(title: String, apps: [GroupedAppListing]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.title2.bold())
                Spacer()
                if !apps.isEmpty { Text("\(apps.count)").font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal)
            if apps.isEmpty {
                Text("Apps from your repositories will appear here.")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(apps) { app in
                            Button { selectedApp = app } label: { AppStoreCard(listing: app) }
                                .buttonStyle(.plain)
                        }
                    }.padding(.horizontal)
                }
            }
        }
    }

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Browse Categories").font(.title2.bold()).padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    categoryPill("Productivity", symbol: "checklist")
                    categoryPill("Utilities", symbol: "wrench.and.screwdriver")
                    categoryPill("Entertainment", symbol: "play.rectangle")
                    categoryPill("Games", symbol: "gamecontroller")
                }.padding(.horizontal)
            }
        }
    }

    private func categoryPill(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.subheadline.weight(.medium))
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.background, in: Capsule())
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
