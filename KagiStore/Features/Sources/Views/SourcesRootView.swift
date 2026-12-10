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
struct SourcesRootView: View {
    let container: AppContainer

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @Query(sort: \StoredRepoNews.date, order: .reverse) private var cachedNews: [StoredRepoNews]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @AppStorage(DiscoverPreferenceStore.alertsKey) private var alertsStorage = ""

    @State private var panel: SourcesFeature.Panel = .repositories
    @State private var showingAddSource = false
    @State private var isRefreshing = false
    @State private var statusMessage: String?
    @State private var sourceFilter: SourceFilter = .all
    @State private var sourceToUnlock: StoredRepoSource?

    private var visibleSources: [StoredRepoSource] {
        switch sourceFilter {
        case .all:
            sources
        case .pinned:
            sources.filter(\.isFavorite)
        case .needsReview:
            sources.filter { SourceHealthState(source: $0) != .current }
        }
    }

    private var uniqueNews: [StoredRepoNews] {
        RepoNewsDeduplicator.unique(cachedNews)
    }

    var body: some View {
        List {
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

            switch panel {
            case .repositories:
                sourceRows
            case .news:
                newsRows
            }
        }
        .navigationTitle("Sources")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAddSource = true
                } label: {
                    Label("Add source", systemImage: "plus")
                }
            }
            if panel == .repositories {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await refreshAll() }
                    } label: {
                        if isRefreshing {
                            ProgressView()
                        } else {
                            Label("Audit sources", systemImage: "checkmark.shield")
                        }
                    }
                    .disabled(isRefreshing || sources.isEmpty)
                }
            }
        }
        .sheet(isPresented: $showingAddSource) {
            NavigationStack {
                AddSourceSheet { name, url in
                    addSource(name: name, url: url)
                }
            }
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
        return Section("Repository Health") {
            LabeledContent("Recently verified", value: "\(healthyCount) of \(sources.count)")
            LabeledContent("Needs review", value: "\(sources.count - healthyCount)")
            Picker("Filter sources", selection: $sourceFilter) {
                ForEach(SourceFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            Button {
                Task { await refreshAll() }
            } label: {
                HStack {
                    Label(isRefreshing ? "Auditing sources…" : "Run live audit", systemImage: "checkmark.shield")
                    Spacer()
                    if isRefreshing { ProgressView() }
                }
            }
            .disabled(isRefreshing)
            Text(
                "Checks each feed over the network. A failed refresh keeps its last known-good "
                    + "catalog available offline."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func sourceRow(_ source: StoredRepoSource) -> some View {
        let health = SourceHealthState(source: source)
        let cachedCount = cachedApps.filter { $0.sourceID == source.id }.count
        let refreshedLabel = source.lastRefreshedAt == .distantPast
            ? "Never refreshed"
            : source.lastRefreshedAt.formatted(date: .abbreviated, time: .omitted)
        let latencyLabel = source.lastRefreshDuration.map { String(format: "%.2f s", $0) } ?? "No latency"
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(source.name).font(.subheadline.weight(.medium))
                if source.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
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
            }
            .font(.caption2)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var sourceRows: some View {
        if sources.isEmpty {
            Section {
                ContentUnavailableView(
                    "No sources yet",
                    systemImage: "antenna.radiowaves.left.and.right",
                    description: Text("Add an AltStore-compatible repository URL to populate the catalog.")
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
            Section("Repositories") {
                ForEach(visibleSources) { source in
                    NavigationLink {
                        SourceDetailView(source: source)
                    } label: {
                        sourceRow(source)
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
            }
        }
    }

    @ViewBuilder
    private var newsRows: some View {
        if uniqueNews.isEmpty {
            Section {
                ContentUnavailableView(
                    "No news yet",
                    systemImage: "newspaper",
                    description: Text("Refresh a source to pull its release notes.")
                )
            }
        } else {
            Section("Across \(Set(uniqueNews.map(\.sourceID)).count) source(s)") {
                ForEach(uniqueNews) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.subheadline.weight(.semibold))
                        if let detail = item.detail, !detail.isEmpty {
                            Text(detail).font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 6) {
                            Text(item.sourceName)
                            if let date = item.date {
                                Text("·")
                                Text(date, format: .dateTime.month(.abbreviated).day())
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }

    private func addSource(name: String, url: URL) {
        modelContext.insert(StoredRepoSource(name: name, url: url))
        statusMessage = "Source added. Pull to refresh the storefront once the feed is reachable."
    }

    private func deleteSources(at offsets: IndexSet) {
        for index in offsets where visibleSources.indices.contains(index) {
            modelContext.delete(visibleSources[index])
        }
    }

    private func refreshAll() async {
        guard !sources.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await container.logger.record(.sourceRefreshStarted)
        let outcome = await SourceRefreshCoordinator().refresh(
            sources: sources,
            cachedApps: cachedApps,
            cachedNews: cachedNews,
            context: modelContext,
            feedKeys: await savedFeedKeys()
        )
        statusMessage = outcome.message ?? "Refreshed \(outcome.refreshed) source\(outcome.refreshed == 1 ? "" : "s")."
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
    private func savedFeedKeys() async -> [UUID: Data] {
        var keys: [UUID: Data] = [:]
        for source in sources {
            if let key = try? await container.vault.data(for: SourceFeedKeychainKey.key(for: source.id)) {
                keys[source.id] = key
            }
        }
        return keys
    }
}

private enum SourceFilter: String, CaseIterable, Identifiable {
    case all
    case pinned
    case needsReview

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .pinned: "Pinned"
        case .needsReview: "Review"
        }
    }
}
