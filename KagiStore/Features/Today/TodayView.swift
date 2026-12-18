// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

struct TodayView: View {
    let container: AppContainer
    @Environment(\.appReduceMotionEnabled) private var reduceMotion

    @Query(sort: \StoredRepoNews.date, order: .reverse) private var stories: [StoredRepoNews]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @State private var selectedListing: GroupedAppListing?
    @State private var selectedStory: StoredRepoNews?
    @Namespace private var productZoom

    private var listings: [GroupedAppListing] {
        let enabledSourceIDs = Set(sources.filter { $0.isHiddenFromDiscover != true }.map(\.id))
        return DiscoverListingDeduplicator.grouped(
            cachedApps.filter { enabledSourceIDs.contains($0.sourceID) }.map(\.storefrontPackage)
        )
    }

    private var visibleStories: [StoredRepoNews] {
        let enabledSourceIDs = Set(sources.filter { $0.isHiddenFromDiscover != true }.map(\.id))
        return stories.filter { enabledSourceIDs.contains($0.sourceID) }
    }

    private var popular: [GroupedAppListing] {
        Array(listings.sorted { lhs, rhs in
            if lhs.sourceCount != rhs.sourceCount { return lhs.sourceCount > rhs.sourceCount }
            return lhs.bundleIdentifier.localizedStandardCompare(rhs.bundleIdentifier) == .orderedAscending
        }.prefix(12))
    }

    private var recent: [GroupedAppListing] {
        Array(listings.sorted { lhs, rhs in
            let left = lhs.apps.compactMap(\.releaseDate).max() ?? .distantPast
            let right = rhs.apps.compactMap(\.releaseDate).max() ?? .distantPast
            return left == right
                ? lhs.bundleIdentifier.localizedStandardCompare(rhs.bundleIdentifier) == .orderedAscending
                : left > right
        }.prefix(12))
    }

    private var featuredCategories: [String] {
        let counts = listings.reduce(into: [String: Int]()) { result, listing in
            let categories = Set(listing.apps.compactMap { package -> String? in
                guard let category = package.category?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !category.isEmpty else { return nil }
                return category
            })
            for category in categories { result[category, default: 0] += 1 }
        }
        return counts.sorted { lhs, rhs in
            lhs.value == rhs.value
                ? lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
                : lhs.value > rhs.value
        }.prefix(3).map(\.key)
    }

    private func package(for story: StoredRepoNews) -> AppPackage? {
        let rawIdentifiers = (story.appBundleIdentifiers ?? []) + (story.appBundleIdentifier.map { [$0] } ?? [])
        let identifiers = Set(rawIdentifiers.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
        guard !identifiers.isEmpty else { return nil }
        return listings.first { identifiers.contains($0.bundleIdentifier.lowercased()) }?.apps.first
    }

    private func sourceName(for package: AppPackage) -> String {
        guard let sourceID = package.sourceID else { return "Featured app" }
        return sources.first { $0.id == sourceID }?.name ?? "Featured app"
    }

    var body: some View {
        StorefrontScreen {
            if let story = visibleStories.first {
                editorialCard(story, package: package(for: story))
            } else if listings.isEmpty {
                offlineState
            }

            if let listing = recent.first ?? popular.first, let package = listing.apps.first {
                StorefrontHeroCard(
                    package: package,
                    eyebrow: sourceName(for: package)
                ) {
                    openProductPage(listing)
                }
                .storefrontTransitionSource(id: listing.id, in: productZoom)
                .accessibilityIdentifier("today-featured-story")
            }

            StorefrontHorizontalShelf(
                title: "Popular Apps",
                subtitle: "Widely available across your enabled sources",
                listings: popular,
                open: openProductPage,
                onGet: queue,
                onOpenInstalled: openInstalledApp
            )
            StorefrontHorizontalShelf(
                title: "Hot This Week",
                subtitle: "Recent source updates",
                listings: recent,
                open: openProductPage,
                onGet: queue,
                onOpenInstalled: openInstalledApp
            )

            if !visibleStories.isEmpty { storyShelf }

            ForEach(featuredCategories, id: \.self) { category in
                StorefrontHorizontalShelf(
                    title: category,
                    subtitle: "A few picks from your catalog",
                    listings: listings.filter { listing in
                        listing.apps.contains { $0.category?.localizedCaseInsensitiveCompare(category) == .orderedSame }
                    },
                    open: openProductPage,
                    onGet: queue,
                    onOpenInstalled: openInstalledApp
                )
            }

            appRows(title: "New & Noteworthy", entries: recent)
        }
        .navigationTitle("Today")
        .navigationDestination(item: $selectedListing) { listing in
            AppDetailView(
                listing: listing,
                container: container,
                manager: container.downloads,
                relatedListings: listings
            )
            .modifier(StorefrontZoomNavigation(sourceID: listing.id, namespace: productZoom))
        }
        .sheet(item: $selectedStory) { story in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(story.sourceName.uppercased())
                            .font(.caption.weight(.bold)).tracking(1)
                            .foregroundStyle(StorefrontStyle.blue)
                        Text(story.title).font(.largeTitle.weight(.bold))
                        if let date = story.date {
                            Text(date.formatted(date: .long, time: .omitted))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let detail = story.detail {
                            Text(detail).font(.body).lineSpacing(4)
                        }
                        if let url = story.url {
                            Link(destination: url) {
                                Label("Read Source Story", systemImage: "arrow.up.right")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                    }
                    .padding(20)
                }
                .background { AppTheme.canvasBackground.ignoresSafeArea() }
                .navigationTitle("Release Story")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { selectedStory = nil }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func editorialCard(_ story: StoredRepoNews, package: AppPackage?) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                selectedStory = story
            }
            AppHaptics.buttonTap()
        } label: {
            ZStack(alignment: .bottomLeading) {
                StorefrontStyle.card
                if let artworkURL = package?.screenshotURLs?.first ?? package?.iconURL {
                    DownsampledRemoteImage(url: artworkURL, pixelSize: CGSize(width: 900, height: 500)) { image in
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill().overlay(.black.opacity(0.42))
                        } else {
                            StorefrontStyle.card
                        }
                    }
                } else {
                    LinearGradient(
                        colors: [StorefrontStyle.blue.opacity(0.72), StorefrontStyle.blue.opacity(0.16), .black.opacity(0.64)],
                        startPoint: .topTrailing,
                        endPoint: .bottomLeading
                    )
                }
                LinearGradient(
                    colors: [.clear, .black.opacity(0.78)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(story.sourceName.uppercased())  ·  RELEASE STORY")
                        .font(.caption.weight(.bold)).tracking(0.8)
                        .foregroundStyle(.white.opacity(0.78))
                    Text(story.title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                    if let detail = story.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(2)
                    }
                    if let date = story.date {
                        Text(date.formatted(date: .abbreviated, time: .omitted))
                            .font(.caption).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .padding(20)
            }
            .frame(maxWidth: .infinity, minHeight: 218, maxHeight: 218, alignment: .bottomLeading)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(StorefrontStyle.hairline, lineWidth: 1)
            }
        }
        .buttonStyle(StorefrontPressStyle())
        .accessibilityHint("Opens the full release story")
    }

    private var offlineState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.title2).foregroundStyle(.secondary)
            Text("Your storefront is ready when sources are available.")
                .font(.headline)
            Text("Cached apps and release stories will appear here after a source refresh.")
                .font(.subheadline).foregroundStyle(.secondary)
            Button {
                if sources.isEmpty {
                    container.tabs.sourcesPresented = true
                } else {
                    container.tabs.select(.discover)
                }
            } label: {
                Label(
                    sources.isEmpty ? "Add a Source" : "Browse Apps",
                    systemImage: sources.isEmpty ? "plus" : "square.stack.3d.up"
                )
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StorefrontStyle.surface(radius: 22))
        .accessibilityElement(children: .combine)
    }

    private var storyShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            StorefrontSectionTitle(title: "Release Stories")
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(visibleStories.prefix(12)) { story in
                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                                selectedStory = story
                            }
                            AppHaptics.buttonTap()
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(story.sourceName.uppercased())
                                    .font(.caption.weight(.bold)).tracking(0.7)
                                    .foregroundStyle(StorefrontStyle.blue)
                                Text(story.title)
                                    .font(.headline).lineLimit(3)
                                Spacer(minLength: 4)
                                Text(story.date?.formatted(date: .abbreviated, time: .omitted) ?? "Release story")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(width: 230, height: 116, alignment: .leading)
                            .padding(14)
                            .background(StorefrontStyle.surface())
                        }
                        .buttonStyle(StorefrontPressStyle())
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollClipDisabledIfAvailable()
        }
    }

    private func appRows(title: String, entries: [GroupedAppListing], subtitle: String? = nil) -> some View {
        Group {
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    StorefrontSectionTitle(title: title, subtitle: subtitle)
                    ForEach(entries.prefix(5)) { listing in
                        if let package = listing.apps.first {
                            StorefrontAppRow(
                                package: package,
                                sourceCount: listing.sourceCount,
                                onOpen: { openProductPage(listing) },
                                onOpenInstalled: { openInstalledApp(package) },
                                onDownloadAndSign: { queue(package) },
                                onSendToContainer: { send(package) },
                                onChooseVersion: { openProductPage(listing) }
                            )
                            .storefrontTransitionSource(id: listing.id, in: productZoom)
                        }
                    }
                }
            }
        }
    }

    private func openProductPage(_ listing: GroupedAppListing) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
            selectedListing = listing
        }
        AppHaptics.buttonTap()
    }

    private func openInstalledApp(_ package: AppPackage) {
        Task { @MainActor in
            let didOpen = await container.installationCoordinator.openApp(bundleIdentifier: package.bundleIdentifier)
            if !didOpen {
                ConfirmedInstallationRegistry.remove(package.bundleIdentifier)
                container.tabs.select(.library)
            }
        }
    }

    private func queue(_ package: AppPackage) {
        guard package.requiresPatreon != true,
              let url = package.downloadURL,
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return }
        _ = container.downloads.enqueue(
            name: package.name,
            from: url,
            expectedBytes: package.fileSizeBytes,
            expectedSHA256: package.sha256
        )
        container.tabs.requestStoreInstall(for: package.bundleIdentifier)
    }

    private func send(_ package: AppPackage) {
        guard package.requiresPatreon != true, let url = package.downloadURL else { return }
        container.tabs.requestSandboxImport(url)
        container.tabs.select(.discover)
    }
}
