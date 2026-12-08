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

    @State private var panel: SourcesFeature.Panel = .repositories
    @State private var showingAddSource = false
    @State private var isRefreshing = false
    @State private var statusMessage: String?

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
                            Label("Refresh all", systemImage: "arrow.clockwise")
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
        .alert("Sources", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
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
        } else {
            Section("Repositories") {
                ForEach(sources) { source in
                    NavigationLink {
                        SourceDetailView(source: source)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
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
        if cachedNews.isEmpty {
            Section {
                ContentUnavailableView(
                    "No news yet",
                    systemImage: "newspaper",
                    description: Text("Refresh a source to pull its release notes.")
                )
            }
        } else {
            Section("Across \(Set(cachedNews.compactMap(\.sourceID)).count) source(s)") {
                ForEach(cachedNews) { item in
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
        for index in offsets where sources.indices.contains(index) {
            modelContext.delete(sources[index])
        }
    }

    private func refreshAll() async {
        guard !sources.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let outcome = await SourceRefreshCoordinator().refresh(
            sources: sources,
            cachedApps: cachedApps,
            cachedNews: cachedNews,
            context: modelContext
        )
        statusMessage = outcome.message ?? "Refreshed \(outcome.refreshed) source\(outcome.refreshed == 1 ? "" : "s")."
    }
}
