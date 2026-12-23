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
    @Binding var compatibilityFilter: SearchCompatibilityFilter
    let sources: [AppSource]
    let categories: [AppCategory]

    var body: some View {
        DisclosureGroup("Filters and sorting") {
            Picker("Sort", selection: $sortOrder) {
                ForEach(SearchSortOrder.allCases) { order in
                    Text(order.label).tag(order)
                }
            }
            Toggle("In Library only", isOn: $installedOnly)
            Picker("Category", selection: $categoryFilter) {
                Text("All categories").tag(nil as AppCategory?)
                ForEach(categories, id: \.self) { category in
                    Text(category.displayName).tag(Optional(category))
                }
            }
            Picker("Source", selection: $sourceFilter) {
                Text("All sources").tag(nil as URL?)
                ForEach(sources) { source in
                    Text(source.name).tag(Optional(source.id))
                }
            }
            Picker("iOS compatibility", selection: $compatibilityFilter) {
                ForEach(SearchCompatibilityFilter.allCases, id: \.self) { filter in
                    Text(filter.label).tag(filter)
                }
            }
        }
        .font(.subheadline)
    }
}
