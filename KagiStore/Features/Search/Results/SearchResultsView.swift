//
//  SearchResultsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Result rows inserted into the search screen's single native List.
struct SearchResultsView: View {
    let results: [String]
    let onSelect: (String) -> Void

    var body: some View {
        if results.isEmpty {
            ContentUnavailableView("No Results", systemImage: "questionmark.circle")
        } else {
            ForEach(results, id: \.self) { name in
                Button {
                    onSelect(name)
                } label: {
                    Label(name, systemImage: "app.dashed")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name)
            }
        }
    }
}
