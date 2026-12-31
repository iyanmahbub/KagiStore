//
//  SearchSuggestionsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Query completions and recent terms rendered as compact, accessible rows.
struct SearchSuggestionsView: View {
    let suggestions: [String]
    var onRemove: ((String) -> Void)? = nil
    let onSelect: (String) -> Void

    var body: some View {
        ForEach(suggestions, id: \.self) { term in
            HStack(spacing: Theme.Spacing.small) {
                Button {
                    onSelect(term)
                } label: {
                    HStack(spacing: Theme.Spacing.medium) {
                        Image(systemName: "magnifyingglass")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 24)
                        Text(term)
                            .font(.subheadline)
                            .foregroundStyle(Theme.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: Theme.Control.minimumHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search for \(term)")
                .accessibilityIdentifier("search.suggestion.\(term)")

                if let onRemove {
                    Button {
                        onRemove(term)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.tertiary)
                            .frame(width: Theme.Control.minimumHitTarget, height: Theme.Control.minimumHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove recent search \(term)")
                    .accessibilityIdentifier("search.recent.remove.\(term)")
                }
            }
            .listRowSeparator(.visible)
        }
    }
}
