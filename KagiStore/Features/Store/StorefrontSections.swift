//
//  StorefrontSections.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// The paging banner carousel at the top of a catalog tab.
///
/// One card per entry, each nearly a page wide, snapping card-by-card as the
/// finger lifts — the App Store's featured strip. The cards are built from the
/// entries the active sources published; there is no separate banner feed to
/// keep in sync, so a banner can never advertise something the catalog does not
/// contain. A lazy horizontal stack keeps off-screen artwork and card views out
/// of the initial render, which matters when a source publishes a large catalog.
struct StoreFeaturedBannerCarousel: View {
    let entries: [SourceCatalog.Entry]
    let onSelect: (StoreApp) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: Theme.Spacing.medium) {
                    ForEach(entries, id: \.app.bundleIdentifier) { entry in
                        Button {
                            onSelect(entry.app)
                        } label: {
                            card(entry)
                        }
                        .buttonStyle(.plain)
                        .containerRelativeFrame(.horizontal, count: 1, span: 1, spacing: Theme.Spacing.medium)
                        .accessibilityLabel(
                            "\(entry.app.name), featured, \(entry.app.developerName ?? "Source app")")
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, Theme.Layout.horizontalScreenInset, for: .scrollContent)
        }
        .accessibilityIdentifier("storefront.featuredBanners")
    }

    private func card(_ entry: SourceCatalog.Entry) -> some View {
        ZStack(alignment: .bottomLeading) {
            // Artwork first, with the icon as the fallback so a source without
            // screenshots still gets a full-bleed card.
            Color.clear
                .overlay {
                    AsyncImage(url: artURL(for: entry)) { image in
                        image
                            .resizable()
                            .scaledToFill()
                    } placeholder: {
                        LinearGradient(
                            colors: [Theme.accent.opacity(0.55), Theme.accent.opacity(0.25)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }
                }
                .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.72)],
                startPoint: .center,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 6) {
                Text("FEATURED")
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.85))
                Text(entry.app.name)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    AppIconView(url: entry.app.iconURL, size: 24)
                    Text(entry.app.developerName ?? entry.app.category.displayName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
            }
            .padding(Theme.Spacing.cardPadding)
        }
        .frame(height: 210)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.editorial, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.editorial, style: .continuous))
    }

    private func artURL(for entry: SourceCatalog.Entry) -> URL? {
        entry.app.screenshots.first ?? entry.app.iconURL
    }
}

/// The ranked chart: three rows tall, paged sideways, with the rank number set
/// in the leading column and a hairline that starts where the *text* starts
/// rather than at the card's edge.
///
/// Only what the catalog holds is ranked — the order is the catalog's, so the
/// chart cannot invent a popularity it has not measured. Each row's pill is the
/// same `StoreAcquirePill` the product page uses; here `GET` carries the person
/// to the product page, where the install choices live.
struct StoreTopChartsRail: View {
    let entries: [SourceCatalog.Entry]
    let onSelect: (StoreApp) -> Void

    private let rowHeight: CGFloat = 64

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHGrid(
                rows: [
                    GridItem(.fixed(rowHeight), spacing: 0),
                    GridItem(.fixed(rowHeight), spacing: 0),
                    GridItem(.fixed(rowHeight), spacing: 0),
                ],
                spacing: 0
            ) {
                ForEach(Array(entries.enumerated()), id: \.element.app.bundleIdentifier) { item in
                    row(rank: item.offset + 1, entry: item.element)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .frame(height: rowHeight * 3)
        .accessibilityIdentifier("storefront.topCharts")
    }

    private func row(rank: Int, entry: SourceCatalog.Entry) -> some View {
        Button {
            onSelect(entry.app)
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: Theme.Spacing.medium) {
                    Text("\(rank)")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, alignment: .leading)
                        .monospacedDigit()

                    AppIconView(url: entry.app.iconURL, size: 44)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.app.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(entry.app.developerName ?? entry.app.category.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    // The chart row owns one action. Keep GET as a visual status
                    // pill so it cannot compete with the row's button semantics.
                    StoreAcquirePill(phase: .get, isInteractive: false)
                }
                .padding(.leading, Theme.Layout.horizontalScreenInset)
                .padding(.trailing, Theme.Layout.horizontalScreenInset)
                .frame(height: rowHeight - 1, alignment: .center)

                // Inset to the text's leading edge: rank column + icon + spacing.
                Rectangle()
                    .fill(Theme.separator)
                    .frame(height: 0.5)
                    .padding(.leading, Theme.Layout.horizontalScreenInset + 20 + Theme.Spacing.medium + 44 + Theme.Spacing.medium)
            }
            .frame(width: 320)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.app.name), number \(rank) in the chart")
        .accessibilityHint("Opens app details")
        .accessibilityIdentifier("store.topCharts.\(entry.app.bundleIdentifier)")
    }
}
