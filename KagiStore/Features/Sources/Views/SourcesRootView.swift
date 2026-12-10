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
    @State private var showingSourceTransfer = false
    @State private var showingScanner = false
    @State private var showingCuratedDirectory = false
    @State private var isRefreshing = false
    @State private var statusMessage: String?
    @State private var sourceFilter: SourceFilter = .all
    @State private var sourceSort: SourceSort = .pinnedFirst
    @State private var searchText = ""
    @State private var sourceToUnlock: StoredRepoSource?

    private var visibleSources: [StoredRepoSource] {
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
                let lhsCount = cachedApps.filter { $0.sourceID == lhs.id }.count
                let rhsCount = cachedApps.filter { $0.sourceID == rhs.id }.count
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

    private var uniqueNews: [StoredRepoNews] {
        RepoNewsDeduplicator.unique(cachedNews)
    }

    var body: some View {
        List {
            if panel == .repositories {
                Section {
                    let cacheState = cachedApps.isEmpty ? "OFFLINE CACHE EMPTY" : "OFFLINE CACHE READY"
                    Text("\(cacheState) · \(sources.count) REPOSITORIES")
                        .font(.caption.weight(.semibold))
                        .tracking(0.6)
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

            switch panel {
            case .repositories:
                sourceRows
            case .news:
                newsRows
            }
        }
        .navigationTitle("Sources")
        .searchable(text: $searchText, prompt: "Filter repositories")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("Sort sources", selection: $sourceSort) {
                        ForEach(SourceSort.allCases) { sort in
                            Text(sort.title).tag(sort)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort repositories")
            }
            if panel == .repositories {
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                        .accessibilityLabel("Reorder repositories")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Paste or enter URLs", systemImage: "link") {
                        showingAddSource = true
                    }
                    Button("Scan QR Code", systemImage: "qrcode.viewfinder") {
                        showingScanner = true
                    }
                    Button("Import / Export Source List", systemImage: "square.and.arrow.up.on.square") {
                        showingSourceTransfer = true
                    }
                    Button("Curated Directory", systemImage: "books.vertical") {
                        showingCuratedDirectory = true
                    }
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
                AddSourceSheet { entries in
                    addSources(entries)
                }
            }
        }
        .sheet(isPresented: $showingSourceTransfer) {
            SourceTransferSheet(onImport: addSources)
        }
        .sheet(isPresented: $showingScanner) {
            SourceQRScannerSheet { scannedValue in
                do {
                    let imported = try SourceListTransfer().parseLines(scannedValue)
                    addSources(imported.entries)
                } catch {
                    statusMessage = error.localizedDescription
                }
                showingScanner = false
            }
        }
        .sheet(isPresented: $showingCuratedDirectory) {
            CuratedDirectorySheet(onAdd: addSources)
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
        let latencyLabel = source.lastRefreshDuration.map {
            "\(Int(($0 * 1_000).rounded())) ms"
        } ?? "No latency"
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(source.name).font(.subheadline.weight(.medium))
                Text(trustLabel(for: source))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(source.isVerifiedOfficial == true ? .green : .secondary)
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
                HStack(spacing: 5) {
                    Circle()
                        .fill(latencyColor(for: source))
                        .frame(width: 7, height: 7)
                    Label(health.title, systemImage: health.symbol)
                        .foregroundStyle(health.tint)
                }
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
                        SourceDetailView(
                            source: source,
                            container: container,
                            onRequestDownloads: requestDownloads
                        )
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
                .onMove(perform: moveSources)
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

    private func requestDownloads(_ packages: [AppPackage]) {
        for package in packages {
            guard let url = package.downloadURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil else {
                continue
            }
            _ = container.downloads.enqueue(name: package.name, from: url)
        }
    }

    private func trustLabel(for source: StoredRepoSource) -> String {
        if source.isVerifiedOfficial == true { return "Verified Official" }
        return source.url.host?.lowercased() == "github.com" ? "GitHub Release" : "Community"
    }

    private func latencyColor(for source: StoredRepoSource) -> Color {
        guard source.lastRefreshFailed != true,
              let duration = source.lastRefreshDuration else {
            return .red
        }
        if duration < 0.3 { return .green }
        if duration < 1 { return .yellow }
        return .red
    }

    private func addSources(_ entries: [SourceTransferEntry]) {
        let existingURLs = Set(sources.map { $0.url.absoluteString })
        let additions = entries.filter { !existingURLs.contains($0.url.absoluteString) }
        for entry in additions {
            modelContext.insert(StoredRepoSource(name: entry.name, url: entry.url, mirrorURL: entry.mirrorURL))
        }
        guard !additions.isEmpty else {
            statusMessage = "Every valid source in that batch is already configured."
            return
        }
        do {
            try modelContext.save()
            statusMessage = "Added \(additions.count) source(s). Refreshing their cached catalogs."
            Task { await refreshAll() }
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

private enum SourceSort: String, CaseIterable, Identifiable {
    case pinnedFirst
    case name
    case appCount
    case recentlyUpdated
    case offlineOrErrors
    case manualOrder

    var id: String { rawValue }
    var title: String {
        switch self {
        case .pinnedFirst: "Pinned First"
        case .name: "Name"
        case .appCount: "App Count"
        case .recentlyUpdated: "Recently Updated"
        case .offlineOrErrors: "Offline / Errors"
        case .manualOrder: "Custom Order"
        }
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
