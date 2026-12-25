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
    var accessibilityID: String? = nil

    var body: some View {
        AnyView(
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Theme.secondary)
                    .accessibilityHidden(true)
                TextField(LocalizedStringKey(placeholder), text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier(accessibilityID.map { "\($0).field" } ?? "")
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.secondary)
                            .accessibilityHidden(true)
                    }
                    .accessibilityLabel("Clear search")
                    .accessibilityIdentifier(accessibilityID.map { "\($0).clear" } ?? "")
                }
            }
            .padding(Theme.Spacing.control)
            .background(
                Theme.quaternary.opacity(0.5),
                in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        )
    }
}
