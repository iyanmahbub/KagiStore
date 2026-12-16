// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

struct SourceListView: View {
    @Environment(\.modelContext) private var modelContext
    let sources: [StoredRepoSource]
    let container: AppContainer
    let onRefresh: () async -> Void
    let onRequestDownloads: ([AppPackage]) -> Void
    let onAddSources: ([SourceTransferEntry]) -> Void
    @State private var showingQuickAdd = false
    @AppStorage("sources.sortOrder") private var sortOrderRaw = SourceSortOrder.alphabetical.rawValue
    @AppStorage("sources.healthFilter") private var healthFilterRaw = SourceHealthFilter.all.rawValue
    @State private var showingHealthAudit = false

    private var sortOrder: SourceSortOrder {
        SourceSortOrder(rawValue: sortOrderRaw) ?? .alphabetical
    }

    private var healthFilter: SourceHealthFilter {
        SourceHealthFilter(rawValue: healthFilterRaw) ?? .all
    }

    /// Pinned sources always lead; within each group the user's chosen order applies.
    private var orderedSources: [StoredRepoSource] {
        let sorted = sources.sorted { lhs, rhs in
            switch sortOrder {
            case .alphabetical: lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .recentlyUpdated: lhs.lastRefreshedAt > rhs.lastRefreshedAt
            }
        }
        return sorted.filter(\.isFavorite) + sorted.filter { !$0.isFavorite }
    }

    private var visibleSources: [StoredRepoSource] {
        orderedSources.filter { healthFilter.includes(SourceHealthState(source: $0)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("All Sources")
                        .font(.title2.bold())
                    if !sources.isEmpty {
                        Text("\(visibleSources.count) of \(sources.count) · \(healthFilter.title)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Button {
                    showingQuickAdd = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add source")
                Menu {
                    Picker("Sort", selection: $sortOrderRaw) {
                        ForEach(SourceSortOrder.allCases, id: \.rawValue) { order in
                            Label(order.title, systemImage: order.symbol).tag(order.rawValue)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort sources")
                Menu {
                    Picker("Filter by health", selection: $healthFilterRaw) {
                        ForEach(SourceHealthFilter.allCases) { filter in
                            Label(filter.title, systemImage: filter.symbol).tag(filter.rawValue)
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("Filter sources by health")
                Button {
                    showingHealthAudit = true
                } label: {
                    Image(systemName: "checkmark.shield")
                }
                .accessibilityLabel("Audit source health")
                Button("Refresh") { Task { await onRefresh() } }
                    .font(.subheadline)
            }
            .padding(.horizontal)

            if sources.isEmpty {
                Text("Add a source to populate your storefront.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else if visibleSources.isEmpty {
                ContentUnavailableView(
                    "No sources in this health filter",
                    systemImage: healthFilter.symbol,
                    description: Text("Choose another filter to review your configured sources.")
                )
                .padding(.horizontal)
            } else {
                ForEach(visibleSources) { source in
                    NavigationLink {
                        SourceDetailView(
                            source: source,
                            container: container,
                            onRequestDownloads: onRequestDownloads
                        )
                    } label: {
                        sourceRow(source)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .sheet(isPresented: $showingHealthAudit) {
            SourceHealthAuditView(sources: orderedSources, onRefresh: onRefresh)
        }
        .sheet(isPresented: $showingQuickAdd) {
            QuickAddSourceSheet(
                existingURLs: Set(sources.map { $0.url.absoluteString }),
                onAdd: onAddSources
            )
        }
    }

    private func sourceRow(_ source: StoredRepoSource) -> some View {
        let health = SourceHealthState(source: source)
        return HStack(spacing: 12) {
            Image(systemName: source.isVerifiedOfficial == true ? "checkmark.seal.fill" : "shippingbox.fill")
                .foregroundStyle(source.isVerifiedOfficial == true ? Color.green : Color.accentColor)
                .frame(width: 36, height: 36)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(source.name)
                        .font(.headline)
                        .lineLimit(1)
                    if source.isVerifiedOfficial == true {
                        Text("OFFICIAL")
                            .font(.system(size: 8, weight: .bold, design: .rounded))
                            .tracking(0.5)
                            .foregroundStyle(.green)
                    }
                }
                Text(source.url.host ?? source.url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Label(
                    source.lastRefreshedAt == .distantPast
                        ? health.title
                        : "\(health.title) · \(source.lastRefreshedAt.formatted(.relative(presentation: .named)))",
                    systemImage: health.symbol
                )
                .font(.caption2)
                .foregroundStyle(health.tint)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                source.isFavorite.toggle()
                try? modelContext.save()
            } label: {
                Image(systemName: source.isFavorite ? "pin.fill" : "pin")
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(source.isFavorite ? "Unpin source" : "Pin source")
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

/// Persisted ordering choices for the source list.
enum SourceSortOrder: String, CaseIterable {
    case alphabetical
    case recentlyUpdated

    var title: String {
        switch self {
        case .alphabetical: "Name"
        case .recentlyUpdated: "Last Refreshed"
        }
    }

    var symbol: String {
        switch self {
        case .alphabetical: "textformat.abc"
        case .recentlyUpdated: "clock.arrow.circlepath"
        }
    }
}

enum SourceHealthFilter: String, CaseIterable, Identifiable {
    case all
    case healthy
    case needsAttention

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All Health"
        case .healthy: "Healthy"
        case .needsAttention: "Needs Attention"
        }
    }

    var symbol: String {
        switch self {
        case .all: "checkmark.shield"
        case .healthy: "checkmark.seal.fill"
        case .needsAttention: "exclamationmark.triangle.fill"
        }
    }

    func includes(_ state: SourceHealthState) -> Bool {
        switch self {
        case .all: true
        case .healthy: state == .current
        case .needsAttention: state != .current
        }
    }
}

private struct SourceHealthAuditView: View {
    @Environment(\.dismiss) private var dismiss
    let sources: [StoredRepoSource]
    let onRefresh: () async -> Void
    @State private var isRefreshing = false

    private var summary: (healthy: Int, attention: Int) {
        let healthy = sources.filter { SourceHealthState(source: $0) == .current }.count
        return (healthy, sources.count - healthy)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Healthy", value: "\(summary.healthy)")
                    LabeledContent("Needs review", value: "\(summary.attention)")
                    Text("Health reflects HTTPS transport and the time of the last successful refresh. "
                         + "It is not a guarantee that a repository or app package is safe.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: { Text("Audit Summary") }
                Section {
                    ForEach(sources) { source in
                        auditRow(source)
                    }
                } header: { Text("Source Details") }
            }
            .navigationTitle("Source Health Audit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            isRefreshing = true
                            await onRefresh()
                            isRefreshing = false
                        }
                    } label: {
                        if isRefreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(isRefreshing || sources.isEmpty)
                    .accessibilityLabel("Refresh sources")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func auditRow(_ source: StoredRepoSource) -> some View {
        let health = SourceHealthState(source: source)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(health.title, systemImage: health.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(health.tint)
                Spacer()
                if source.isVerifiedOfficial == true {
                    Label("Official", systemImage: "checkmark.seal.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }
            Text(source.name)
                .font(.subheadline)
            Text(source.url.absoluteString)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text(health.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            if source.lastRefreshedAt != .distantPast {
                HStack {
                    Text("Last success: \(source.lastRefreshedAt.formatted(date: .abbreviated, time: .shortened))")
                    if let duration = source.lastRefreshDuration {
                        Text("· \(Int((duration * 1_000).rounded())) ms")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }
}
