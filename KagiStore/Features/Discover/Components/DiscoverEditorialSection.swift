// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

struct DiscoverEditorialSection: View {
    let items: [StoredRepoNews]
    let listings: [GroupedAppListing]
    let container: AppContainer
    let manager: DownloadManager
    let usesCellular: Bool
    let onRequestDownloads: ([AppPackage]) -> Void
    @State private var presentation: DiscoverEditorialPresentation?

    private var featuredUpdate: StoredRepoNews? {
        items.first { item in
            guard let date = item.date, date >= Date.now.addingTimeInterval(-14 * 24 * 60 * 60) else {
                return false
            }
            let title = item.title.localizedLowercase
            let detail = item.detail?.localizedLowercase ?? ""
            let looksLikeVersion = title.range(
                of: #"\bv?\d+(?:\.\d+){1,}\b"#,
                options: .regularExpression
            ) != nil
            let updateTerms = ["major", "release", "update", "updated", "version", "changelog"]
            return looksLikeVersion || updateTerms.contains { title.contains($0) || detail.contains($0) }
        }
    }

    private var collections: [DiscoverEditorialCollection] {
        let datedListings = listings
            .filter { latestReleaseDate(for: $0) != nil }
            .sorted { (latestReleaseDate(for: $0) ?? .distantPast) > (latestReleaseDate(for: $1) ?? .distantPast) }
        let ratedListings = listings
            .filter { $0.apps.first?.rating.map { $0 >= 4 } == true }
            .sorted { ($0.apps.first?.rating ?? 0) > ($1.apps.first?.rating ?? 0) }
        let gameListings = listings.filter {
            matchesKeywords($0, keywords: ["game", "arcade", "puzzle", "quest", "play"])
        }
        let retroListings = listings.filter { matchesKeywords($0, keywords: ["emulator", "retro", "console", "rom"]) }
        let tweakedListings = listings.filter { listing in
            listing.apps.contains { $0.isTweaked == true }
                || matchesKeywords(listing, keywords: ["tweaked", "patched", "modified"])
        }

        return [
            collection(
                id: "recent-releases",
                title: "Latest Releases",
                subtitle: "Sorted by source-reported release date",
                symbol: "sparkles",
                listings: datedListings
            ),
            collection(
                id: "top-rated",
                title: "Top Rated",
                subtitle: "Ratings supplied by app sources",
                symbol: "star.fill",
                listings: ratedListings
            ),
            collection(
                id: "games",
                title: "Games & Puzzles",
                subtitle: "Explore games across your repositories",
                symbol: "gamecontroller.fill",
                listings: gameListings
            ),
            collection(
                id: "retro",
                title: "Retro & Emulation",
                subtitle: "Classic systems and retro-inspired tools",
                symbol: "gamecontroller",
                listings: retroListings
            ),
            collection(
                id: "tweaked",
                title: "Modified Builds",
                subtitle: "Source-declared tweaked and patched versions",
                symbol: "slider.horizontal.3",
                listings: tweakedListings
            )
        ].filter { !$0.listings.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !collections.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Collections")
                        .font(.title2.bold())
                        .padding(.horizontal)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(collections) { collection in
                                Button {
                                    presentation = .collection(collection)
                                } label: {
                                    collectionCard(collection)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }

            if let featuredUpdate {
                Button {
                    presentation = .story(featuredUpdate)
                } label: {
                    featuredUpdateBanner(featuredUpdate)
                }
                .buttonStyle(.plain)
                .padding(.horizontal)
            }

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Latest from Sources")
                        .font(.title2.bold())
                    Spacer()
                    if !items.isEmpty {
                        Text("\(items.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal)
                if items.isEmpty {
                    Text("Release stories from refreshed sources will appear here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(items.prefix(8)) { item in
                                storyCard(item)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }
        }
        .sheet(item: $presentation) { item in
            switch item {
            case .story(let story):
                NavigationStack {
                    RepoNewsStoryView(
                        story: story,
                        listings: listings,
                        container: container,
                        manager: manager,
                        usesCellular: usesCellular,
                        onRequestDownloads: onRequestDownloads
                    )
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { presentation = nil }
                        }
                    }
                }
                .presentationDragIndicator(.visible)
            case .collection(let collection):
                DiscoverEditorialCollectionSheet(
                    collection: collection,
                    allListings: listings,
                    container: container,
                    manager: manager,
                    usesCellular: usesCellular,
                    onRequestDownloads: onRequestDownloads
                )
                .presentationDragIndicator(.visible)
            }
        }
    }

}

private extension DiscoverEditorialSection {
    func collection(
        id: String,
        title: String,
        subtitle: String,
        symbol: String,
        listings: [GroupedAppListing]
    ) -> DiscoverEditorialCollection {
        DiscoverEditorialCollection(
            id: id,
            title: title,
            subtitle: subtitle,
            symbol: symbol,
            listings: Array(listings.prefix(12))
        )
    }

    func latestReleaseDate(for listing: GroupedAppListing) -> Date? {
        listing.apps.compactMap(\.releaseDate).max()
    }

    func matchesKeywords(_ listing: GroupedAppListing, keywords: [String]) -> Bool {
        let package = listing.apps.first
        let text = "\(package?.category ?? "") \(package?.name ?? "") \(listing.bundleIdentifier)"
            .localizedLowercase
        return keywords.contains { text.contains($0) }
    }

    func collectionCard(_ collection: DiscoverEditorialCollection) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(collection.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(collection.subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text("\(collection.listings.count) apps · View collection")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ProductAppIcon(
                url: collection.listings.first?.apps.first?.iconURL,
                seed: collection.listings.first?.bundleIdentifier ?? collection.id
            )
            .frame(width: 88, height: 88)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .padding(14)
        .containerRelativeFrame(.horizontal) { width, _ in min(340, width - 32) }
        .frame(height: 118, alignment: .leading)
        .background {
            DiscoverAdaptiveGradient(
                seed: collection.id,
                iconURL: collection.listings.first?.apps.first?.iconURL
            )
            .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
        }
        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 21, style: .continuous)
                .strokeBorder(.white.opacity(0.18))
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens a collection with a Get All option")
    }

    func featuredUpdateBanner(_ story: StoredRepoNews) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 4) {
                Text("LATEST SOURCE UPDATE")
                    .font(.caption2.weight(.bold))
                    .tracking(1)
                    .foregroundStyle(.white.opacity(0.78))
                Text(story.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Text(story.sourceName)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.78))
            }
            Spacer(minLength: 4)
            Image(systemName: "arrow.up.right")
                .foregroundStyle(.white.opacity(0.8))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            DiscoverAdaptiveGradient(seed: story.title, iconURL: nil)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    func storyCard(_ story: StoredRepoNews) -> some View {
        Button {
            presentation = .story(story)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Label(story.sourceName.uppercased(), systemImage: "newspaper")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                Text(story.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                Spacer(minLength: 0)
                Text(story.date?.formatted(date: .abbreviated, time: .omitted) ?? "Announcement")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 220, height: 112, alignment: .leading)
            .padding(14)
            .crystalSurface(cornerRadius: 18, tint: AppTheme.accent)
        }
        .buttonStyle(.plain)
    }
}

private struct DiscoverEditorialCollection: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let listings: [GroupedAppListing]
}

private enum DiscoverEditorialPresentation: Identifiable {
    case story(StoredRepoNews)
    case collection(DiscoverEditorialCollection)

    var id: String {
        switch self {
        case .story(let story): "story-\(story.id)"
        case .collection(let collection): "collection-\(collection.id)"
        }
    }
}

private struct DiscoverEditorialCollectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let collection: DiscoverEditorialCollection
    let allListings: [GroupedAppListing]
    let container: AppContainer
    let manager: DownloadManager
    let usesCellular: Bool
    let onRequestDownloads: ([AppPackage]) -> Void

    private var collectionPackages: [AppPackage] {
        collection.listings.compactMap { $0.apps.first }.filter { $0.downloadURL != nil }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(collection.subtitle, systemImage: collection.symbol)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Source-provided metadata can be incomplete. Review each listing before signing or sharing.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    ForEach(collection.listings) { listing in
                        NavigationLink(value: listing) {
                            collectionRow(listing)
                        }
                    }
                } header: {
                    Text("Apps · \(collection.listings.count)")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(collection.title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: GroupedAppListing.self) { listing in
                AppDetailView(
                    listing: listing,
                    container: container,
                    manager: manager,
                    relatedListings: allListings,
                    usesCellular: usesCellular,
                    requestDownload: { package in onRequestDownloads([package]) }
                )
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    onRequestDownloads(collectionPackages)
                    dismiss()
                } label: {
                    Label("Get All \(collectionPackages.count)", systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .disabled(collectionPackages.isEmpty)
                .padding(.horizontal)
                .padding(.top, 8)
                .background(.bar)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func collectionRow(_ listing: GroupedAppListing) -> some View {
        let package = listing.apps.first
        return HStack(spacing: 12) {
            ProductAppIcon(url: package?.iconURL, seed: listing.bundleIdentifier)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(package?.name ?? listing.bundleIdentifier)
                    .font(.subheadline.weight(.semibold))
                Text("\(package?.developerName ?? "Independent developer") · \(package?.version ?? "Unknown")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let rating = package?.rating {
                    Label(String(format: "%.1f", rating), systemImage: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 3)
    }
}
