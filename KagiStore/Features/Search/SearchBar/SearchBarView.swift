//
//  SearchBarView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Inline search field used at the top of the Store and Library
/// lists. Root tabs intentionally use this plain `String` binding rather
/// than `.searchable`: on iOS 27 the latter can recurse through SwiftUI's
/// search/toolbar preference graph during launch.
struct SearchBarView: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        AnyView(
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(placeholder, text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(Theme.Spacing.control)
            .background(
                .quaternary.opacity(0.5),
                in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        )
    }
}
