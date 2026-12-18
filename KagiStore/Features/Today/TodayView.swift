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

    var body: some View {
        StorefrontScreen {
            if let story = visibleStories.first {
                editorialCard(story)
            } else if let package = recent.first?.apps.first, let listing = recent.first {
                StorefrontHeroCard(package: package, eyebrow: "From your sources") {
                    openProductPage(listing)
                }
                .storefrontTransitionSource(id: listing.id, in: productZoom)
            } else {
                offlineState
            }

            if !visibleStories.isEmpty { storyShelf }
            appRows(
                title: "Widely Available",
                entries: popular,
                subtitle: "Listed by more of your sources"
            )
            appRows(title: "Recently Updated", entries: recent)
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

    private func editorialCard(_ story: StoredRepoNews) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                selectedStory = story
            }
            AppHaptics.buttonTap()
        } label: {
            ZStack(alignment: .bottomLeading) {
                StorefrontStyle.card
                LinearGradient(
                    colors: [StorefrontStyle.blue.opacity(0.22), .clear, .black.opacity(0.52)],
                    startPoint: .topTrailing,
                    endPoint: .bottomLeading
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

    private func queue(_ package: AppPackage) {
        guard package.requiresPatreon != true, let url = package.downloadURL else { return }
        _ = container.downloads.enqueue(name: package.name, from: url, expectedBytes: package.fileSizeBytes, expectedSHA256: package.sha256)
        container.tabs.select(.library)
    }

    private func send(_ package: AppPackage) {
        guard package.requiresPatreon != true, let url = package.downloadURL else { return }
        container.tabs.requestSandboxImport(url)
        container.tabs.select(.discover)
    }
}
