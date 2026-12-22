//
//  SearchFiltersView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Result ordering choices shared by the filter control and search actor.
enum SearchSortOrder: String, CaseIterable, Identifiable, Hashable, Sendable {
    case relevance, newest, name
    var id: String { rawValue }
    var label: String {
        switch self {
        case .relevance: return "Relevance"
        case .newest: return "Newest"
        case .name: return "Name"
        }
    }
}

/// Result narrowing: sort order and "installed only".
struct SearchFiltersView: View {
    @Binding var sortOrder: SearchSortOrder
    @Binding var installedOnly: Bool

    var body: some View {
        Picker("Sort", selection: $sortOrder) {
            ForEach(SearchSortOrder.allCases) { order in
                Text(order.label).tag(order)
            }
        }
        Toggle("Installed only", isOn: $installedOnly)
    }
}
