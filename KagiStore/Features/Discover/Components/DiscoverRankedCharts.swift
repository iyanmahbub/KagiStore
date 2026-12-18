// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftUI
import UIKit

struct DiscoverRankedCharts: View {
    let listings: [GroupedAppListing]
    let sources: [StoredRepoSource]
    let libraryApps: [StoredLibraryApp]
    let sandboxedBundleIdentifiers: Set<String>
    let manager: DownloadManager
    let onRequestDownload: (AppPackage) -> Void
    let onRequestInstall: (AppPackage, StoreInstallMode) -> Void
    let onSignWithTweaks: (GroupedAppListing) -> Void
    let onCloneSideBySide: (GroupedAppListing) -> Void
    let onInstallToSandbox: (GroupedAppListing) -> Void
    let onOpenSandbox: () -> Void
    let isWatchlisted: (String) -> Bool
    let toggleWatchlist: (String) -> Void
    let hasUpdateAlert: (String) -> Bool
    let toggleUpdateAlert: (String) -> Void
    @Binding var selection: GroupedAppListing?
    @State private var selectedPage = 0

    private var pages: [ChartPage] {
        let uniqueListings = DiscoverListingDeduplicator.unique(listings)
        guard !uniqueListings.isEmpty else { return [] }
        let recentlyUpdated = uniqueListings.sorted { left, right in
            let leftDate = left.apps.compactMap(\.releaseDate).max() ?? .distantPast
            let rightDate = right.apps.compactMap(\.releaseDate).max() ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            return left.bundleIdentifier.localizedStandardCompare(right.bundleIdentifier) == .orderedAscending
        }
        let widelyAvailable = uniqueListings.sorted { left, right in
            if left.sourceCount != right.sourceCount { return left.sourceCount > right.sourceCount }
            return left.bundleIdentifier.localizedStandardCompare(right.bundleIdentifier) == .orderedAscending
        }
        return [
            ChartPage(
                title: "Widely Available",
                subtitle: "Ordered by how many of your sources carry each app",
                symbol: "square.stack.3d.up.fill",
                listings: widelyAvailable
            ),
            ChartPage(
                title: "Top Rated",
                subtitle: "Ratings supplied by app sources",
                symbol: "star.fill",
                listings: uniqueListings.sorted {
                    let leftRating = $0.apps.first?.rating ?? 0
                    let rightRating = $1.apps.first?.rating ?? 0
                    if leftRating != rightRating { return leftRating > rightRating }
                    return $0.bundleIdentifier.localizedStandardCompare($1.bundleIdentifier) == .orderedAscending
                }
            ),
            ChartPage(
                title: "Latest Releases",
                subtitle: "Sorted by source-reported release date",
                symbol: "sparkles",
                listings: recentlyUpdated
            )
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Explore Apps")
                    .font(.title2.bold())
                Spacer()
                Text("Swipe to explore")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            if pages.isEmpty {
                Text("Charts will appear when your sources have apps.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                GeometryReader { geometry in
                    TabView(selection: $selectedPage) {
                        ForEach(Array(pages.enumerated()), id: \.offset) { entry in
                            chartPage(entry.element, width: max(0, geometry.size.width - 32))
                                .tag(entry.offset)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .automatic))
                    .accessibilityLabel("App charts")
                    .accessibilityValue("\(pages[min(selectedPage, pages.count - 1)].title), page \(selectedPage + 1) of \(pages.count)")
                    .accessibilityHint("Swipe to browse chart categories")
                }
                .frame(height: 354)
            }
        }
    }

    private func chartPage(_ page: ChartPage, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(page.title)
                        .font(.headline)
                    Text(page.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Image(systemName: page.symbol)
                    .foregroundStyle(.tint)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 4)

            LazyHGrid(
                rows: Array(repeating: GridItem(.flexible(minimum: 88), spacing: 0), count: 3),
                spacing: 0
            ) {
                ForEach(Array(page.listings.prefix(3).enumerated()), id: \.element.id) { entry in
                    let listing = entry.element
                    DiscoverRankedChartRow(
                        listing: listing,
                        rank: entry.offset + 1,
                        source: listing.apps.first?.sourceID.flatMap { sourceID in
                            sources.first { $0.id == sourceID }
                        },
                        libraryApp: installedApp(for: listing),
                        isSandboxed: sandboxedBundleIdentifiers.contains(
                            baseBundleIdentifier(listing.bundleIdentifier)
                        ),
                        manager: manager,
                        onRequestDownload: onRequestDownload,
                        onRequestInstall: onRequestInstall,
                        onSignWithTweaks: onSignWithTweaks,
                        onCloneSideBySide: onCloneSideBySide,
                        onInstallToSandbox: onInstallToSandbox,
                        onOpenSandbox: onOpenSandbox,
                        isWatchlisted: isWatchlisted,
                        toggleWatchlist: toggleWatchlist,
                        hasUpdateAlert: hasUpdateAlert,
                        toggleUpdateAlert: toggleUpdateAlert,
                        selection: $selection
                    )
                    .frame(width: max(0, width - 20))
                }
            }
            .frame(width: max(0, width - 20), height: 294)
            .padding(.horizontal, 10)
        }
        .frame(width: width, height: 354, alignment: .topLeading)
        .crystalSurface(cornerRadius: 22, tint: AppTheme.accent)
    }

    private func installedApp(for listing: GroupedAppListing) -> StoredLibraryApp? {
        let bundleIdentifier = baseBundleIdentifier(listing.bundleIdentifier)
        return libraryApps.first {
            baseBundleIdentifier($0.bundleIdentifier) == bundleIdentifier
        }
    }

    private func baseBundleIdentifier(_ value: String) -> String {
        value.components(separatedBy: ".clone.").first?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            ?? value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

private struct DiscoverRankedChartRow: View {
    let listing: GroupedAppListing
    let rank: Int
    let source: StoredRepoSource?
    let libraryApp: StoredLibraryApp?
    let isSandboxed: Bool
    let manager: DownloadManager
    let onRequestDownload: (AppPackage) -> Void
    let onRequestInstall: (AppPackage, StoreInstallMode) -> Void
    let onSignWithTweaks: (GroupedAppListing) -> Void
    let onCloneSideBySide: (GroupedAppListing) -> Void
    let onInstallToSandbox: (GroupedAppListing) -> Void
    let onOpenSandbox: () -> Void
    let isWatchlisted: (String) -> Bool
    let toggleWatchlist: (String) -> Void
    let hasUpdateAlert: (String) -> Bool
    let toggleUpdateAlert: (String) -> Void
    @Binding var selection: GroupedAppListing?

    private var package: AppPackage? { listing.apps.first }

    private var stage: OneViewInstallButton.Stage {
        guard let url = package?.downloadURL, !url.isFileURL else {
            return .unavailable("This source does not provide a downloadable archive.")
        }
        return OneViewInstallButton.Stage(download: manager.downloads.first { $0.remoteURL == url })
    }

    private var updateAvailable: Bool {
        guard let libraryApp, let package else { return false }
        return PreSignValidator.compareVersions(libraryApp.version, isLessThan: package.version)
    }

    var body: some View {
        rowContent
            .contextMenu {
                contextMenuItems
            } preview: {
                chartPreview
            }
    }

    private var rowContent: some View {
        HStack(spacing: 9) {
            Text("\(rank)")
                .font(.system(.subheadline, design: .rounded, weight: .bold).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 22)
            appButton
            acquisitionButton
        }
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
    }

    private var appButton: some View {
        Button {
            selection = listing
        } label: {
            HStack(spacing: 9) {
                artwork
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(package?.name ?? listing.bundleIdentifier)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(developerSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    metadataLine
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var metadataLine: some View {
        HStack(spacing: 6) {
            if let rating = package?.rating {
                Label(String(format: "%.1f", rating), systemImage: "star.fill")
                    .foregroundStyle(.orange)
            }
            if let category = package?.category, !category.isEmpty {
                Text(category)
            }
            if let size = package?.fileSizeBytes {
                Text(fileSize(size))
            }
            if let date = package?.releaseDate {
                Text(date.formatted(.relative(presentation: .named)))
            }
            sourceBadge
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .lineLimit(1)
    }

    @ViewBuilder
    private var acquisitionButton: some View {
        if stage.isDownloading {
            OneViewInstallCompactButton(
                stage: stage,
                install: { if let package { onRequestDownload(package) } },
                cancel: cancelDownload
            )
        } else {
            Button {
                if isSandboxed {
                    onOpenSandbox()
                } else if updateAvailable, let package {
                    onRequestDownload(package)
                } else if libraryApp != nil || stage.isCompleted {
                    selection = listing
                } else if let package {
                    onRequestDownload(package)
                }
            } label: {
                Text(actionTitle)
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .foregroundStyle(.white)
                    .background(actionTint, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!isSandboxed && libraryApp == nil && !stage.isActionable)
            .accessibilityLabel(actionTitle)
        }
    }

    private var actionTitle: String {
        if isSandboxed { return "CONTAINER" }
        if updateAvailable { return "UPDATE" }
        if libraryApp != nil || stage.isCompleted { return "OPEN" }
        return stage.title.uppercased()
    }

    private var actionTint: Color {
        if isSandboxed { return .purple }
        if updateAvailable { return .orange }
        if libraryApp != nil { return .green }
        return .accentColor
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button("View Details", systemImage: "info.circle") { selection = listing }
        Button("Sign with Tweaks", systemImage: "slider.horizontal.3") {
            onSignWithTweaks(listing)
        }
        Button("Clone Side-by-Side", systemImage: "square.on.square") {
            onCloneSideBySide(listing)
        }
        if let package, let downloadURL = package.downloadURL, !downloadURL.isFileURL {
            Button("Download & Sign", systemImage: "signature") {
                onRequestInstall(package, .downloadAndSign)
            }
            Button("Send to Container", systemImage: "shippingbox") {
                onInstallToSandbox(listing)
            }
            Menu("Install Options", systemImage: "arrow.down.app") {
                ForEach(StoreInstallMode.allCases.filter { $0 != .downloadAndSign }) { mode in
                    Button(mode.title, systemImage: mode.symbol) {
                        onRequestInstall(package, mode)
                    }
                }
            }
            Button("Copy IPA Link", systemImage: "link") {
                UIPasteboard.general.string = downloadURL.absoluteString
            }
        }
        Button("Choose Version / Source", systemImage: "list.bullet.rectangle") {
            selection = listing
        }
        Button("Open Container", systemImage: "shippingbox") { onOpenSandbox() }
        Divider()
        Button(
            isWatchlisted(listing.bundleIdentifier) ? "Remove from Watchlist" : "Add to Watchlist",
            systemImage: "bookmark"
        ) {
            toggleWatchlist(listing.bundleIdentifier)
        }
        Button(
            hasUpdateAlert(listing.bundleIdentifier) ? "Turn Off Update Alerts" : "Notify on Updates",
            systemImage: "bell"
        ) {
            toggleUpdateAlert(listing.bundleIdentifier)
        }
        Button("Copy Bundle ID", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = listing.bundleIdentifier
        }
    }

    private var chartPreview: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProductAppIcon(url: package?.iconURL, seed: listing.bundleIdentifier)
                .frame(width: 72, height: 72)
            Text(package?.name ?? listing.bundleIdentifier)
                .font(.headline)
            Text(developerSubtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(listing.availabilityDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 260, alignment: .leading)
        .crystalSurface(cornerRadius: 22, tint: AppTheme.accent)
    }

    @ViewBuilder
    private var artwork: some View {
        if let iconURL = package?.iconURL {
            DownsampledRemoteImage(url: iconURL, pixelSize: CGSize(width: 64, height: 64)) { image in
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    SkeletonShimmerView(cornerRadius: 12)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            Image(systemName: "app.fill")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder
    private var sourceBadge: some View {
        if let source {
            let health = SourceHealthState(source: source)
            if health != .current {
                Image(systemName: health.symbol)
                    .foregroundStyle(health.tint)
                    .accessibilityLabel(health.title)
            }
        }
    }

    private var developerSubtitle: String {
        guard let package else { return "Your Sources" }
        let developer = package.developerName ?? source?.name ?? "Independent developer"
        guard let subtitle = package.subtitle, !subtitle.isEmpty else { return developer }
        return "\(developer) · \(subtitle)"
    }

    private func fileSize(_ bytes: Int64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }

    private func cancelDownload() {
        guard let url = package?.downloadURL,
              let download = manager.downloads.first(where: { $0.remoteURL == url }) else {
            return
        }
        manager.cancel(download.id)
    }
}

private struct ChartPage {
    let title: String
    let subtitle: String
    let symbol: String
    let listings: [GroupedAppListing]
}
