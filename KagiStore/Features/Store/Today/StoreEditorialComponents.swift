//
//  StoreEditorialComponents.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

/// A large editorial entry that uses only artwork published by the source.
/// The dark artwork surface and scrim remain in place if the image fails.
struct StoreEditorialHero: View {
    let hero: SourceCatalog.Editorial.Hero
    let action: (StoreApp) -> Void

    private var app: StoreApp { hero.entry.app }
    private var artwork: URL? { app.screenshots.first }

    var body: some View {
        Button {
            action(app)
        } label: {
            VStack(alignment: .leading, spacing: Theme.Spacing.cardPadding) {
                Spacer(minLength: 72)
                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    Text(LocalizedStringKey(hero.kind.title))
                        .font(Theme.Typography.editorialEyebrow)
                        .foregroundStyle(artwork == nil ? Theme.primary : Theme.Editorial.secondaryText)
                    HStack(alignment: .bottom, spacing: Theme.Spacing.medium) {
                        AppIconView(url: app.iconURL, size: 56)
                        VStack(alignment: .leading, spacing: Theme.Spacing.xSmall) {
                            Text(app.name)
                                .font(Theme.Typography.editorialTitle)
                                .foregroundStyle(artwork == nil ? Theme.primary : Theme.Editorial.text)
                                .lineLimit(2)
                            if let subtitle = app.subtitle ?? app.developerName {
                                Text(subtitle)
                                    .font(.subheadline)
                                    .foregroundStyle(artwork == nil ? Theme.secondary : Theme.Editorial.secondaryText)
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right.circle.fill")
                            .font(.title3)
                            .foregroundStyle(artwork == nil ? Theme.accent : Theme.Editorial.text)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(Theme.Spacing.cardPadding)
            .frame(maxWidth: .infinity, minHeight: 280, alignment: .bottomLeading)
            .background { artworkBackground }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.editorial, style: .continuous))
        }
        .buttonStyle(ThemePressButtonStyle())
        .storeAppActions(for: app, sourceURL: hero.entry.sources.first) { action(app) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(NSLocalizedString(hero.kind.accessibilityTitle, comment: "")): \(app.name)")
        .accessibilityHint("Opens app details")
        .accessibilityIdentifier("store.hero.\(app.bundleIdentifier)")
    }

    @ViewBuilder
    private var artworkBackground: some View {
        if let artwork {
            ZStack {
                Theme.Editorial.artworkFallback
                AppArtworkView(url: artwork)
                Theme.Editorial.artworkScrim
            }
        } else {
            ZStack {
                Theme.cardBackground
                Theme.tintSoft
            }
        }
    }
}

/// A bounded, lazy shelf. Its artwork strip, if available, is not invented
/// or replaced with a stock image when the publisher provides none.
struct StoreEditorialRail: View {
    let entries: [SourceCatalog.Entry]
    let action: (StoreApp) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Theme.Spacing.medium) {
                ForEach(entries.prefix(8), id: \.app.bundleIdentifier) { entry in
                    Button {
                        action(entry.app)
                    } label: {
                        StoreEditorialTile(entry: entry)
                    }
                    .buttonStyle(ThemePressButtonStyle())
                    .storeAppActions(for: entry.app, sourceURL: entry.sources.first) { action(entry.app) }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(String(format: NSLocalizedString("Featured app: %@", comment: ""), entry.app.name))
                    .accessibilityHint("Opens app details")
                    .accessibilityIdentifier("store.featured.\(entry.app.bundleIdentifier)")
                }
            }
            .padding(.vertical, Theme.Spacing.xSmall)
        }
    }
}

private struct StoreEditorialTile: View {
    let entry: SourceCatalog.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let artwork = entry.app.screenshots.first {
                AppArtworkView(url: artwork, maxPixelSize: 420)
                    .frame(height: 76)
                    .frame(maxWidth: .infinity)
                    .background(Theme.tintSoft)
            } else {
                HStack(spacing: Theme.Spacing.small) {
                    AppIconView(url: entry.app.iconURL, size: 42)
                    Text(LocalizedStringKey(entry.app.category.displayName))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(Theme.Spacing.medium)
                .frame(height: 76, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(Theme.tintSoft)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.xSmall) {
                Text(entry.app.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(2)
                if let detail = entry.app.subtitle ?? entry.app.developerName {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(2)
                }
            }
            .padding(Theme.Spacing.medium)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        }
        .frame(width: 220, alignment: .topLeading)
        .frame(minHeight: 144, alignment: .topLeading)
        .background(Theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }
}

/// One publisher in the rail: its name, how many apps it has, and the way in.
///
/// A separate view rather than a label written inline, because the inline label
/// was an expression large enough for the type checker to give up on.
private struct StorePublisherChip: View {
    let name: String
    let appCount: Int

    var body: some View {
        HStack(spacing: Theme.Spacing.medium) {
            Image(systemName: "person.2.fill")
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.xSmall) {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(2)
                Text(countLabel)
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.tertiary)
                .accessibilityHidden(true)
        }
        .padding(Theme.Spacing.medium)
        .frame(width: 220, alignment: .leading)
        .frame(minHeight: 64, alignment: .leading)
        .background(
            Theme.cardBackground,
            in: RoundedRectangle(cornerRadius: Theme.Radius.compactCard, style: .continuous))
    }

    /// The count is composed as a `String`: interpolating it inside `Text("…")`
    /// left the checker choosing between the literal and `StringProtocol`
    /// initializers, which is what it timed out on.
    private var countLabel: String {
        "\(appCount) apps"
    }
}

/// Publisher groups are shown only when the catalog has multiple distinct apps.
struct StorePublisherRail: View {
    let publishers: [SourceCatalog.Editorial.Publisher]
    let action: (SourceCatalog.Editorial.Publisher) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: Theme.Spacing.medium) {
                ForEach(publishers.prefix(6)) { publisher in
                    Button {
                        action(publisher)
                    } label: {
                        StorePublisherChip(
                            name: publisher.name,
                            appCount: publisher.entries.count)
                    }
                    .buttonStyle(ThemePressButtonStyle())
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Shows apps from this developer")
                    .accessibilityIdentifier("store.publisher.\(publisher.id)")
                }
            }
            .padding(.vertical, Theme.Spacing.xSmall)
        }
    }
}

struct StorePublisherView: View {
    let publisher: SourceCatalog.Editorial.Publisher
    let dismiss: () -> Void
    @State private var selectedApp: StoreApp?

    var body: some View {
        NavigationStack {
            List {
                ForEach(publisher.entries, id: \.app.bundleIdentifier) { entry in
                    Button {
                        selectedApp = entry.app
                    } label: {
                        StoreAppRow(entry: entry)
                    }
                    .buttonStyle(.plain)
                    .storeAppActions(for: entry.app, sourceURL: entry.sources.first) { selectedApp = entry.app }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.backdrop)
            .navigationTitle(publisher.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done", action: dismiss) }
            }
            .sheet(item: $selectedApp) { app in
                AppDetailsView(app: app)
                    .kagiEnvironment()
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A quiet, date-led row for publisher-featured releases.
struct StoreEditorialUpdateRow: View {
    let entry: SourceCatalog.Entry

    var body: some View {
        HStack(spacing: Theme.Spacing.medium) {
            AppIconView(url: entry.app.iconURL, size: 42)
            VStack(alignment: .leading, spacing: Theme.Spacing.xSmall) {
                Text(entry.app.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(2)
                if let detail = entry.app.subtitle ?? entry.app.developerName {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: Theme.Spacing.small)
            if let date = entry.newestVersion?.date {
                Text(Theme.shortDate(date))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.trailing)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, Theme.Spacing.small)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A category's real catalog count, presented as a destination rather than a
/// filter badge. The same icon mapping is shared with CategoriesView.
struct StoreCategoryTile: View {
    let category: AppCategory
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.medium) {
                Image(systemName: AppIcons.category(category))
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Spacing.xSmall) {
                    Text(LocalizedStringKey(category.displayName))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primary)
                        .lineLimit(2)
                    Text("\(count) apps")
                        .font(.caption)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.Spacing.medium)
            .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.compactCard, style: .continuous))
        }
        .buttonStyle(ThemePressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows apps in this category")
    }
}

/// Entry to the existing, user-curated collection manager.
struct StoreCollectionsShortcut: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.small) {
                Label("Collections", systemImage: "rectangle.stack")
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.accent)
            .padding(.vertical, Theme.Spacing.xSmall)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("store.shelf.collections")
    }
}

/// Destinations used by the storefront's browse and editorial actions.
enum StoreShelfDestination: String, Identifiable {
    case categories
    case charts
    case collections
    case featured

    var id: String { rawValue }

    var title: String {
        switch self {
        case .categories: return "Categories"
        case .charts: return "Recently Updated"
        case .collections: return "Collections"
        case .featured: return "Featured"
        }
    }
}

struct StoreShelfView: View {
    let destination: StoreShelfDestination
    var category: AppCategory? = nil
    let dismiss: () -> Void

    var body: some View {
        NavigationStack {
            destinationPage
                .navigationTitle(Text(LocalizedStringKey(destination.title)))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done", action: dismiss)
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var destinationPage: some View {
        switch destination {
        case .categories: CategoriesView()
        case .charts: ChartsView(category: category)
        case .collections: CollectionsView()
        case .featured: FeaturedView(category: category)
        }
    }
}

private extension SourceCatalog.Editorial.Hero.Kind {
    var title: String {
        switch self {
        case .featured: return "FEATURED BY SOURCES"
        case .recent: return "LATEST FROM YOUR SOURCES"
        case .catalog: return "FROM YOUR SOURCES"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .featured: return "Featured by sources"
        case .recent: return "Latest from your sources"
        case .catalog: return "From your sources"
        }
    }
}
