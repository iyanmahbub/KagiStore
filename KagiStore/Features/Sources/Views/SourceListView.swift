// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Storage
import SwiftData
import SwiftUI

struct SourceListView: View {
    @Environment(\.modelContext) private var modelContext
    let sources: [StoredRepoSource]
    var onRefresh: () async -> Void
    @AppStorage("sources.sortOrder") private var sortOrderRaw = SourceSortOrder.alphabetical.rawValue

    private var sortOrder: SourceSortOrder {
        SourceSortOrder(rawValue: sortOrderRaw) ?? .alphabetical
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Your Sources").font(.title2.bold())
                Spacer()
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
                Button("Refresh") { Task { await onRefresh() } }.font(.subheadline)
            }.padding(.horizontal)
            if sources.isEmpty {
                Text("Add a source to populate your storefront.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ForEach(orderedSources) { source in
                    NavigationLink { SourceDetailView(source: source) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "shippingbox.fill")
                                .foregroundStyle(.tint)
                                .frame(width: 34, height: 34)
                                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(source.name).font(.headline)
                                Text(source.url.host ?? source.url.absoluteString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(source.lastRefreshedAt == .distantPast
                                     ? "Not refreshed yet"
                                     : "Updated \(source.lastRefreshedAt.formatted(.relative(presentation: .named)))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Button {
                                source.isFavorite.toggle()
                                try? modelContext.save()
                            } label: { Image(systemName: source.isFavorite ? "pin.fill" : "pin") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(source.isFavorite ? "Unpin source" : "Pin source")
                        }
                        .padding(.horizontal).padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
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
