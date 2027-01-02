//
//  SearchFiltersView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Result ordering and catalog filters for the unified search surface.
enum SearchSortOrder: String, CaseIterable, Identifiable, Hashable, Sendable {
    case relevance, newest, name
    var id: String { rawValue }
    var label: String {
        switch self {
        case .relevance: "Relevance"
        case .newest: "Newest"
        case .name: "Name"
        }
    }
}

struct SearchFiltersView: View {
    @Binding var sortOrder: SearchSortOrder
    @Binding var installedOnly: Bool
    @Binding var sourceFilter: URL?
    @Binding var categoryFilter: AppCategory?
    @Binding var developerFilter: String?
    @Binding var releaseTrackFilter: String?
    @Binding var compatibilityFilter: SearchCompatibilityFilter
    let sources: [AppSource]
    let categories: [AppCategory]
    let developers: [String]
    let releaseTracks: [String]
    var showsCatalogFilters = true

    private var activeFilterCount: Int {
        guard showsCatalogFilters else { return 0 }
        return [
            installedOnly,
            sourceFilter != nil,
            categoryFilter != nil,
            developerFilter?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
            releaseTrackFilter?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
            compatibilityFilter != .all,
        ].filter { $0 }.count
    }

    var body: some View {
        DisclosureGroup {

            Picker("Sort", selection: $sortOrder) {
                ForEach(SearchSortOrder.allCases) { order in
                    Text(LocalizedStringKey(order.label)).tag(order)
                }
            }
            if showsCatalogFilters {
                Toggle("In Library only", isOn: $installedOnly)
                Picker("Category", selection: $categoryFilter) {
                    Text("All categories").tag(nil as AppCategory?)
                    ForEach(categories, id: \.self) { category in
                        Text(LocalizedStringKey(category.displayName)).tag(Optional(category))
                    }
                    if let categoryFilter, !categories.contains(categoryFilter) {
                        Text(LocalizedStringKey(categoryFilter.displayName)).tag(Optional(categoryFilter))
                    }
                }
                Picker("Developer", selection: $developerFilter) {
                    Text("All developers").tag(nil as String?)
                    ForEach(developers, id: \.self) { developer in
                        Text(developer).tag(Optional(developer))
                    }
                    if let developerFilter, !developers.contains(developerFilter) {
                        Text(developerFilter).tag(Optional(developerFilter))
                    }
                }
                Picker("Release track", selection: $releaseTrackFilter) {
                    Text("All releases").tag(nil as String?)
                    ForEach(releaseTracks, id: \.self) { track in
                        Text(track == "stable" ? "Stable" : track.capitalized).tag(Optional(track))
                    }
                    if let releaseTrackFilter, !releaseTracks.contains(releaseTrackFilter) {
                        Text(releaseTrackFilter.capitalized).tag(Optional(releaseTrackFilter))
                    }
                }
                Picker("Source", selection: $sourceFilter) {
                    Text("All sources").tag(nil as URL?)
                    ForEach(sources) { source in
                        Text(source.name).tag(Optional(source.id))
                    }
                    if let sourceFilter, !sources.contains(where: { $0.id == sourceFilter }) {
                        Text(sourceFilter.host ?? NSLocalizedString("Unavailable source", comment: ""))
                            .tag(Optional(sourceFilter))
                    }
                }
                Picker("iOS compatibility", selection: $compatibilityFilter) {
                    ForEach(SearchCompatibilityFilter.allCases, id: \.self) { filter in
                        Text(LocalizedStringKey(filter.label)).tag(filter)
                    }
                }
                Text("Catalog filters apply only to app and game results; other scopes are not filtered.")
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
            }
        } label: {
            HStack(spacing: Theme.Spacing.small) {
                Text("Filters and sorting")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.primary)
                Spacer(minLength: 0)
                if activeFilterCount > 0 {
                    Text("\(activeFilterCount) active")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, Theme.Spacing.small)
                        .padding(.vertical, Theme.Spacing.xSmall)
                        .background(Theme.tintSoft, in: Capsule())
                        .accessibilityIdentifier("search.filters.activeCount")
                }
            }
            .contentShape(Rectangle())
        }
        .font(.subheadline)
        .accessibilityValue(activeFilterCount == 0 ? "No active filters" : "\(activeFilterCount) active filters")
        .accessibilityIdentifier("search.filters")
    }
}
