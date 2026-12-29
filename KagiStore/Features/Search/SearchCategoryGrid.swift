//
//  SearchCategoryGrid.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// The Browse grid the Search tab shows before anyone types: two columns of
/// vibrant tiles, one per category the active sources actually publish, plus an
/// `All Apps` tile that clears the filter.
///
/// The tiles are built from `sourceStore.catalog.availableCategories`, not from
/// a fixed list of names, so an empty source list produces no tiles at all
/// rather than tiles that lead nowhere. Counting comes from the same catalog, so
/// the number under a name is the number of apps the tap will show.
struct SearchCategoryGrid: View {
    struct Tile: Identifiable, Equatable {
        /// `nil` is the `All Apps` tile.
        let category: AppCategory?
        let count: Int

        var id: String { category?.rawValue ?? "all" }

        var title: String { category?.displayName ?? "All Apps" }

        var systemImage: String {
            switch category {
            case .games: return "gamecontroller.fill"
            case .entertainment: return "popcorn.fill"
            case .utilities: return "wrench.and.screwdriver.fill"
            case .productivity: return "checklist"
            case .development: return "hammer.fill"
            case .social: return "bubble.left.and.bubble.right.fill"
            case .media: return "play.rectangle.fill"
            case .customization: return "paintbrush.pointed.fill"
            case .education: return "graduationcap.fill"
            case .other: return "shippingbox.fill"
            case nil: return "square.grid.2x2.fill"
            }
        }

        /// Two-stop gradients, one hue family per category. Presentation only:
        /// nothing here claims to be data.
        var gradient: [Color] {
            switch category {
            case .games:
                return [Color(red: 0.42, green: 0.30, blue: 0.95), Color(red: 0.78, green: 0.30, blue: 0.86)]
            case .entertainment:
                return [Color(red: 0.95, green: 0.36, blue: 0.42), Color(red: 0.98, green: 0.62, blue: 0.36)]
            case .utilities:
                return [Color(red: 0.18, green: 0.56, blue: 0.94), Color(red: 0.30, green: 0.80, blue: 0.92)]
            case .productivity:
                return [Color(red: 0.13, green: 0.65, blue: 0.48), Color(red: 0.38, green: 0.82, blue: 0.55)]
            case .development:
                return [Color(red: 0.24, green: 0.27, blue: 0.35), Color(red: 0.44, green: 0.48, blue: 0.60)]
            case .social:
                return [Color(red: 0.95, green: 0.35, blue: 0.62), Color(red: 0.99, green: 0.58, blue: 0.44)]
            case .media:
                return [Color(red: 0.69, green: 0.24, blue: 0.87), Color(red: 0.35, green: 0.36, blue: 0.92)]
            case .customization:
                return [Color(red: 0.98, green: 0.53, blue: 0.25), Color(red: 0.93, green: 0.75, blue: 0.24)]
            case .education:
                return [Color(red: 0.16, green: 0.44, blue: 0.86), Color(red: 0.32, green: 0.66, blue: 0.96)]
            case .other:
                return [Color(red: 0.30, green: 0.44, blue: 0.55), Color(red: 0.48, green: 0.60, blue: 0.70)]
            case nil:
                return [Theme.accent, Theme.accent.opacity(0.6)]
            }
        }
    }

    let tiles: [Tile]
    let onSelect: (AppCategory?) -> Void

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(tiles) { tile in
                Button {
                    onSelect(tile.category)
                } label: {
                    tileBody(tile)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("search.category.\(tile.id)")
                .accessibilityLabel("\(tile.title), \(tile.count) app\(tile.count == 1 ? "" : "s")")
            }
        }
        .padding(.vertical, 4)
    }

    private func tileBody(_ tile: Tile) -> some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: tile.gradient,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // A soft radial highlight, so the gradient reads as light rather
            // than as a flat swatch.
            RadialGradient(
                colors: [.white.opacity(0.28), .clear],
                center: .topTrailing,
                startRadius: 2,
                endRadius: 130
            )

            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: tile.systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                Spacer(minLength: 0)
                Text(LocalizedStringKey(tile.title))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(
                    tile.count == 1
                        ? "1 app"
                        : "\(tile.count.formatted()) apps"
                )
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
            }
            .padding(12)
        }
        .frame(height: 104)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
