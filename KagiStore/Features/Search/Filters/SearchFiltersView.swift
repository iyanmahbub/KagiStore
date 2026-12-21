//
//  SearchFiltersView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Result narrowing: sort order and "installed only".
struct SearchFiltersView: View {
    enum SortOrder: String, CaseIterable, Identifiable {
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

    @Binding var sortOrder: SortOrder
    @Binding var installedOnly: Bool

    var body: some View {
        Picker("Sort", selection: $sortOrder) {
            ForEach(SortOrder.allCases) { order in
                Text(order.label).tag(order)
            }
        }
        Toggle("Installed only", isOn: $installedOnly)
    }
}
