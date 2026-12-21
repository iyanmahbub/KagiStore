//
//  SearchSuggestionsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Query completions rendered under the search bar.
struct SearchSuggestionsView: View {
    let suggestions: [String]
    let onSelect: (String) -> Void

    var body: some View {
        ForEach(suggestions, id: \.self) { term in
            Button {
                onSelect(term)
            } label: {
                Label(term, systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
