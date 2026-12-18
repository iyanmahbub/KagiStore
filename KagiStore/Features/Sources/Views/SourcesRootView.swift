// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

/// Sources domain entry point: repository management and aggregated news.
public enum SourcesFeature {
    /// Rows in the sources console.
    public enum Panel: String, CaseIterable, Identifiable {
        case repositories, news

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .repositories: "Repositories"
            case .news: "News"
            }
        }
    }
}

/// Repository list plus the combined news feed across every source.
struct SourcesRootView: View { // swiftlint:disable:this type_body_length
    let container: AppContainer

    @Environment(\.modelContext) private var modelContext
    @Environment(\.editMode) private var editMode
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @Query(sort: \StoredRepoNews.date, order: .reverse) private var cachedNews: [StoredRepoNews]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @AppStorage(DiscoverPreferenceStore.alertsKey) private var alertsStorage = ""
    @AppStorage("sources.offlineCacheLastSyncedAt") private var lastCacheSyncTimestamp = 0.0

    @State private var panel: SourcesFeature.Panel = .repositories
    @State private var showingAddSource = false
    @State private var showingSourceTransfer = false
    @State private var isRefreshing = false
    @State private var pendingRefreshSources: [UUID: StoredRepoSource] = [:]
    @State private var refreshingSourceIDs: Set<UUID> = []
    @State private var statusMessage: String?
    @State private var sourceFilter: SourceFilter = .all
    @State private var sourceSort: SourceSort = .pinnedFirst
    @State private var searchText = ""
    @State private var sourceToUnlock: StoredRepoSource?

    private var cachedAppCountsBySourceID: [UUID: Int] {
        cachedApps.reduce(into: [UUID: Int]()) { counts, app in
            counts[app.sourceID, default: 0] += 1
        }
    }

    private var visibleSources: [StoredRepoSource] {
        let cachedCounts = cachedAppCountsBySourceID
        let filtered = sources.filter { source in
            let matchesFilter: Bool
            switch sourceFilter {
            case .all: matchesFilter = true
            case .pinned: matchesFilter = source.isFavorite
            case .needsReview: matchesFilter = SourceHealthState(source: source) != .current
            }
            return matchesFilter && (searchText.isEmpty
                || source.name.localizedCaseInsensitiveContains(searchText)
                || source.url.absoluteString.localizedCaseInsensitiveContains(searchText))
        }
        return filtered.sorted { lhs, rhs in
            switch sourceSort {
            case .pinnedFirst:
                if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .name:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .appCount:
                let lhsCount = cachedCounts[lhs.id, default: 0]
                let rhsCount = cachedCounts[rhs.id, default: 0]
                if lhsCount != rhsCount { return lhsCount > rhsCount }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .recentlyUpdated:
                return lhs.lastRefreshedAt > rhs.lastRefreshedAt
            case .offlineOrErrors:
                let lhsNeedsReview = SourceHealthState(source: lhs) != .current
                let rhsNeedsReview = SourceHealthState(source: rhs) != .current
                if lhsNeedsReview != rhsNeedsReview { return lhsNeedsReview }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .manualOrder:
                let leftIndex = lhs.sortIndex ?? Int.max
                let rightIndex = rhs.sortIndex ?? Int.max
                if leftIndex != rightIndex { return leftIndex < rightIndex }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    var uniqueNews: [StoredRepoNews] {
        RepoNewsDeduplicator.unique(cachedNews)
    }

    var body: some View {
        List {
            if panel == .repositories {
                Section {
                    let cacheState = cachedApps.isEmpty ? "OFFLINE CACHE EMPTY" : "OFFLINE CACHE READY"
                    Text("\(cacheState) · \(sources.count) \(sources.count == 1 ? "REPOSITORY" : "REPOSITORIES")")
                        .font(.caption.weight(.semibold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                    Text(lastCacheSyncTimestamp > 0
                         ? "Offline cache last synced \(Date(timeIntervalSince1970: lastCacheSyncTimestamp).formatted(date: .abbreviated, time: .shortened))"
                         : "Offline cache has not synced yet")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(
                        "Add a feed once: its apps power Today and Apps, and game or emulator listings "
                            + "appear in Games when the feed provides game categories."
                    )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Picker("Sources panel", selection: $panel) {
                    ForEach(SourcesFeature.Panel.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }

            if panel == .repositories, !sources.isEmpty {
                sourceHealthSection
            }
            if panel == .repositories, isRefreshing {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Refreshing sources")
                                .font(.subheadline.weight(.semibold))
                            Text("Your cached catalog remains available while feeds update.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Refreshing sources. Cached apps remain available.")
            }

            switch panel {
            case .repositories:
                sourceRows
            case .news:
                newsRows
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
        .navigationTitle("Sources")
        .searchable(text: $searchText, prompt: "Filter repositories")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAddSource = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add source")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if panel == .repositories {
                        Picker("Sort repositories", selection: $sourceSort) {
                            ForEach(SourceSort.allCases) { sort in
                                Text(sort.title).tag(sort)
                            }
                        }
                        Button(editMode?.wrappedValue == .active ? "Done Reordering" : "Reorder Repositories",
                               systemImage: "arrow.up.arrow.down") {
                            editMode?.wrappedValue = editMode?.wrappedValue == .active ? .inactive : .active
                        }
                        Button("Run live audit", systemImage: "checkmark.shield") {
                            Task { await refreshAll() }
                        }
                        .disabled(isRefreshing || sources.isEmpty)
                        Divider()
                    }
                    Button("Import / Export Source List", systemImage: "square.and.arrow.up.on.square") {
                        showingSourceTransfer = true
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More source actions")
            }
        }
        .sheet(isPresented: $showingAddSource) {
            QuickAddSourceSheet(
                existingURLs: Set(sources.map { $0.url.absoluteString }),
                onAdd: { entries in
                    addSources(entries)
                    showingAddSource = false
                }
            )
        }
        .sheet(isPresented: $showingSourceTransfer) {
            SourceTransferSheet(onImport: addSources)
        }
        .sheet(item: $sourceToUnlock) { source in
            SourceEncryptionKeySheet(source: source, vault: container.vault) {
                Task { await refreshAll() }
            }
        }
        .alert("Sources", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private var sourceHealthSection: some View {
        let states = sources.map { SourceHealthState(source: $0) }
        let healthyCount = states.filter { $0 == .current }.count
        return Section {
            LabeledContent("Recently verified", value: "\(healthyCount) of \(sources.count)")
            LabeledContent("Needs review", value: "\(sources.count - healthyCount)")
            Picker("Filter sources", selection: $sourceFilter) {
                ForEach(SourceFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            Text(
                "Checks each feed over the network. A failed refresh keeps its last known-good "
                    + "catalog available offline."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Repository Health")
        }
    }

    private func sourceRow(_ source: StoredRepoSource, cachedCount: Int) -> some View {
        let health = SourceHealthState(source: source)
        let refreshedLabel = source.lastRefreshedAt == .distantPast
            ? "Never refreshed"
            : source.lastRefreshedAt.formatted(date: .abbreviated, time: .omitted)
        let latencyLabel = source.lastRefreshDuration.map {
            "\(Int(($0 * 1_000).rounded())) ms"
        } ?? "No latency"
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(source.name).font(.subheadline.weight(.medium))
                Text(trustLabel(for: source))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(source.isVerifiedOfficial == true ? Color.green : Color.secondary)
                if source.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                }
                if source.isUsingMirror == true {
                    Text("Using Mirror")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }
            Text(source.url.absoluteString)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(spacing: 5) {
                Label(health.title, systemImage: health.symbol)
                    .foregroundStyle(health.tint)
                Spacer(minLength: 4)
                Text("\(cachedCount) cached · \(latencyLabel) · \(refreshedLabel)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .font(.caption2)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var sourceRows: some View {
        let cachedCounts = cachedAppCountsBySourceID
        if sources.isEmpty {
            Section {
                ContentUnavailableView(
                    "No sources yet",
                    systemImage: "antenna.radiowaves.left.and.right",
                    description: Text("Add a supported repository feed URL to populate the catalog.")
                )
            }
        } else if visibleSources.isEmpty {
            Section {
                ContentUnavailableView(
                    "No matching sources",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("Change the filter or pin a repository to see it here.")
                )
            }
        } else {
            Section {
                ForEach(visibleSources) { source in
                    NavigationLink {
                        SourceDetailView(
                            source: source,
                            container: container,
                            onRequestDownloads: requestDownloads
                        )
                    } label: {
                        sourceRow(source, cachedCount: cachedCounts[source.id, default: 0])
                    }
                    .contextMenu {
                        Button("Unlock AES-GCM feed", systemImage: "lock.open") {
                            sourceToUnlock = source
                        }
                        Button(source.isFavorite ? "Unpin source" : "Pin source", systemImage: "pin") {
                            source.isFavorite.toggle()
                            try? modelContext.save()
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            source.isFavorite.toggle()
                            try? modelContext.save()
                        } label: {
                            Label(source.isFavorite ? "Unpin" : "Pin", systemImage: "pin.fill")
                        }
                        .tint(.orange)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            modelContext.delete(source)
                            try? modelContext.save()
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
                .onDelete(perform: deleteSources)
                .onMove(perform: moveSources)
            } header: {
                Text("Repositories")
            }
        }
    }

    private func requestDownloads(_ packages: [AppPackage]) {
        for package in packages {
            guard package.requiresPatreon != true,
                  let url = package.downloadURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil else {
                continue
            }
            _ = container.downloads.enqueue(
                name: package.name,
                from: url,
                expectedBytes: package.fileSizeBytes,
                expectedSHA256: package.sha256
            )
        }
    }

    private func addSources(_ entries: [SourceTransferEntry]) {
        let existingURLs = Set(sources.map { $0.url.absoluteString })
        let additions = entries.filter { !existingURLs.contains($0.url.absoluteString) }
        let addedSources = additions.map { entry in
            StoredRepoSource(name: entry.name, url: entry.url, mirrorURL: entry.mirrorURL)
        }
        for source in addedSources { modelContext.insert(source) }
        guard !addedSources.isEmpty else {
            statusMessage = "Every valid source in that batch is already configured."
            return
        }
        do {
            try modelContext.save()
            statusMessage = "Added \(additions.count) source\(additions.count == 1 ? "" : "s"). "
                + "Refreshing their cached catalogs."
            Task { await refreshSources(addedSources) }
        } catch {
            statusMessage = "The sources could not be saved: \(error.localizedDescription)"
        }
    }

    private func moveSources(from offsets: IndexSet, to destination: Int) {
        var reordered = visibleSources
        reordered.move(fromOffsets: offsets, toOffset: destination)
        for (index, source) in reordered.enumerated() {
            source.sortIndex = index
        }
        sourceSort = .manualOrder
        try? modelContext.save()
    }

    private func deleteSources(at offsets: IndexSet) {
        for index in offsets where visibleSources.indices.contains(index) {
            modelContext.delete(visibleSources[index])
        }
    }

    private func refreshAll() async {
        await refreshSources(sources)
    }

    @MainActor
    private func refreshSources(_ sourcesToRefresh: [StoredRepoSource]) async {
        let pendingSources = sourcesToRefresh.filter { !refreshingSourceIDs.contains($0.id) }
        guard !pendingSources.isEmpty else { return }
        guard !isRefreshing else {
            for source in pendingSources { pendingRefreshSources[source.id] = source }
            return
        }
        isRefreshing = true
        refreshingSourceIDs = Set(pendingSources.map(\.id))
        defer {
            isRefreshing = false
            refreshingSourceIDs.removeAll()
            let queuedSources = Array(pendingRefreshSources.values)
            pendingRefreshSources.removeAll()
            if !queuedSources.isEmpty {
                Task { @MainActor in await refreshSources(queuedSources) }
            }
        }
        await container.logger.record(.sourceRefreshStarted)
        let githubTokens = await SourceGitHubTokenResolver.tokens(
            sources: sourcesToRefresh,
            installedApps: libraryApps,
            vault: container.vault
        )
        let outcome = await SourceRefreshCoordinator().refresh(
            sources: sourcesToRefresh,
            cachedApps: cachedApps,
            cachedNews: cachedNews,
            context: modelContext,
            feedKeys: await savedFeedKeys(for: sourcesToRefresh),
            githubTokens: githubTokens
        )
        container.refreshCertificateHealthWidget()
        statusMessage = outcome.message ?? "Refreshed \(outcome.refreshed) source\(outcome.refreshed == 1 ? "" : "s")."
        if outcome.refreshed > 0 { lastCacheSyncTimestamp = Date.now.timeIntervalSince1970 }
        await container.logger.record(outcome.failures.isEmpty ? .sourceRefreshCompleted : .sourceRefreshFailed)
        if outcome.refreshed > 0 {
            let freshApps = (try? modelContext.fetch(FetchDescriptor<StoredDiscoverApp>())) ?? cachedApps
            await DiscoverUpdateNotifications.checkForUpdates(
                libraryApps: libraryApps,
                cachedApps: freshApps,
                storedIdentifiers: alertsStorage
            )
        }
    }

    @MainActor
    private func savedFeedKeys(for sourcesToRefresh: [StoredRepoSource]) async -> [UUID: Data] {
        var keys: [UUID: Data] = [:]
        for source in sourcesToRefresh {
            if let key = try? await container.vault.data(for: SourceFeedKeychainKey.key(for: source.id)) {
                keys[source.id] = key
            }
        }
        return keys
    }
}
