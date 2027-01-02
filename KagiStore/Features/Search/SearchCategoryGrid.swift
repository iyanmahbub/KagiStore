//
//  SearchCategoryGrid.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// A compact, source-aware category browser for the Search landing state.
/// Categories are derived from the active catalog; no empty destinations are
/// presented. The final tile always returns to the complete app catalog.
struct SearchCategoryGrid: View {
    struct Tile: Identifiable, Equatable {
        /// A nil category represents the complete app catalog.
        let category: AppCategory?
        let count: Int

        var id: String { category?.rawValue ?? "all" }
        var title: String { category?.displayName ?? "All Apps" }
        var itemNoun: String { category == .games ? "games" : "apps" }

        var systemImage: String {
            switch category {
            case .games: return "gamecontroller"
            case .entertainment: return "play.rectangle"
            case .utilities: return "wrench.and.screwdriver"
            case .productivity: return "checklist"
            case .development: return "hammer"
            case .social: return "bubble.left.and.bubble.right"
            case .media: return "play.rectangle"
            case .customization: return "paintbrush.pointed"
            case .education: return "graduationcap"
            case .other: return "square.grid.2x2"
            case nil: return "square.grid.2x2"
            }
        }
    }

    let tiles: [Tile]
    let onSelect: (AppCategory?) -> Void

    private let columns = [
        GridItem(.flexible(), spacing: Theme.Spacing.medium),
        GridItem(.flexible(), spacing: Theme.Spacing.medium),
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: Theme.Spacing.medium) {
            ForEach(tiles) { tile in
                Button {
                    onSelect(tile.category)
                } label: {
                    tileBody(tile)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("search.category.\(tile.id)")
                .accessibilityLabel("\(tile.title), \(tile.count) \(tile.itemNoun)")
                .accessibilityHint("Browse \(tile.title.lowercased()) results.")
            }
        }
        .padding(.vertical, Theme.Spacing.xSmall)
    }

    private func tileBody(_ tile: Tile) -> some View {
        HStack(spacing: Theme.Spacing.medium) {
            Image(systemName: tile.systemImage)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 42, height: 42)
                .background(
                    Theme.tintSoft,
                    in: RoundedRectangle(
                        cornerRadius: Theme.Radius.control, style: .continuous))

            VStack(alignment: .leading, spacing: Theme.Spacing.xSmall) {
                Text(LocalizedStringKey(tile.title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("\(tile.count.formatted()) \(tile.itemNoun)")
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.tertiary)
                .accessibilityHidden(true)
        }
        .padding(Theme.Spacing.medium)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .background(
            Theme.card,
            in: RoundedRectangle(
                cornerRadius: Theme.Radius.compactCard, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.compactCard, style: .continuous)
                .strokeBorder(Theme.separator.opacity(0.55), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.compactCard, style: .continuous))
    }
}
