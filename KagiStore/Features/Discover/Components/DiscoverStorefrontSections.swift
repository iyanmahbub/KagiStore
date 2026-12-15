// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit

/// Editorial feature cards with source attribution, artwork, and a live install affordance.
struct DiscoverHeroCarousel: View {
    let listings: [GroupedAppListing]
    let sources: [StoredRepoSource]
    let manager: DownloadManager
    let onRequestDownload: (AppPackage) -> Void
    let onRequestInstall: (AppPackage, StoreInstallMode) -> Void
    @Binding var selection: GroupedAppListing?
    @State private var selectedPage = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Featured")
                .font(.title2.bold())
                .padding(.horizontal)
            if listings.isEmpty {
                ContentUnavailableView(
                    "Your storefront starts here",
                    systemImage: "sparkles.rectangle.stack",
                    description: Text("Add a repository to discover apps, updates, and release news.")
                )
                .padding(.horizontal)
            } else {
                TabView(selection: $selectedPage) {
                    ForEach(Array(listings.enumerated()), id: \.element.id) { entry in
                        featuredCard(entry.element, rank: entry.offset + 1)
                            .padding(.horizontal)
                            .tag(entry.offset)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .accessibilityLabel("Featured apps")
                .accessibilityValue("Page \(min(selectedPage + 1, listings.count)) of \(listings.count)")
                .accessibilityHint("Swipe to browse featured apps")
                .frame(height: 250)
                .onChange(of: listings.count) { _, count in
                    selectedPage = min(selectedPage, max(0, count - 1))
                }
            }
        }
    }

    private func featuredCard(_ listing: GroupedAppListing, rank: Int) -> some View {
        let package = listing.apps.first
        let sourceName = package.flatMap { item in sources.first { $0.id == item.sourceID }?.name } ?? "Your Sources"
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("FEATURED BY \(sourceName.uppercased())")
                    .font(.caption2.weight(.bold))
                    .tracking(1.1)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Label("#\(rank)", systemImage: "chart.bar.fill")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.18), in: Capsule())
            }
            featuredSummary(for: listing, package: package)
            featuredFooter(for: listing)
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity)
        .frame(height: 220, alignment: .leading)
        .background {
            DiscoverAdaptiveGradient(seed: listing.bundleIdentifier, iconURL: package?.iconURL)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(.white.opacity(0.16))
        }
        .contextMenu {
            if let package, let url = package.downloadURL, !url.isFileURL {
                ForEach(StoreInstallMode.allCases) { mode in
                    Button(mode.title, systemImage: mode.symbol) {
                        onRequestInstall(package, mode)
                    }
                }
                Button("Copy IPA Link", systemImage: "link") {
                    UIPasteboard.general.string = url.absoluteString
                }
            }
            Button("Choose Version or Source", systemImage: "list.bullet.rectangle") {
                selection = listing
            }
        }
    }

    private func featuredSummary(for listing: GroupedAppListing, package: AppPackage?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Button { selection = listing } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(package?.name ?? listing.bundleIdentifier)
                        .font(.title2.bold())
                        .lineLimit(2)
                    Text("\(listing.sourceCount) source\(listing.sourceCount == 1 ? "" : "s")")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.82))
                    Text(package?.version ?? "")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.72))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            featuredArtwork(package?.iconURL)
        }
    }

    @ViewBuilder
    private func featuredArtwork(_ iconURL: URL?) -> some View {
        if let iconURL {
            AsyncImage(url: iconURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                SkeletonShimmerView(cornerRadius: 17, tint: .white)
            }
            .frame(width: 70, height: 70)
            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(.white.opacity(0.25))
            }
        } else {
            Image(systemName: "sparkles.rectangle.stack.fill")
                .font(.system(size: 42))
                .foregroundStyle(.white.opacity(0.78))
                .frame(width: 70, height: 70)
        }
    }

    private func featuredFooter(for listing: GroupedAppListing) -> some View {
        HStack {
            Spacer(minLength: 0)
            OneViewInstallButton(
                stage: installStage(for: listing),
                install: { enqueue(listing) },
                cancel: { cancelDownload(for: listing) },
                open: { selection = listing }
            )
        }
    }

    private func installStage(for listing: GroupedAppListing) -> OneViewInstallButton.Stage {
        guard let downloadURL = listing.apps.first?.downloadURL else {
            return .unavailable("This source does not provide a downloadable archive.")
        }
        return OneViewInstallButton.Stage(download: manager.downloads.first { $0.remoteURL == downloadURL })
    }

    private func enqueue(_ listing: GroupedAppListing) {
        guard let package = listing.apps.first, package.downloadURL != nil else { return }
        onRequestDownload(package)
    }

    private func cancelDownload(for listing: GroupedAppListing) {
        guard let url = listing.apps.first?.downloadURL,
              let download = manager.downloads.first(where: { $0.remoteURL == url }) else {
            return
        }
        manager.cancel(download.id)
    }
}

/// Deduplicated app rows with source-count badges and direct download actions.
struct DiscoverAppListingSection: View {
    let title: String
    let apps: [GroupedAppListing]
    let sources: [StoredRepoSource]
    let manager: DownloadManager
    let onRequestDownload: (AppPackage) -> Void
    let onRequestInstall: (AppPackage, StoreInstallMode) -> Void
    @Binding var selection: GroupedAppListing?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.title2.bold())
                Spacer()
                if !apps.isEmpty { Text("\(apps.count)").font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal)
            if apps.isEmpty {
                Text("Apps from your repositories will appear here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                VStack(spacing: 0) {
                    ForEach(apps) { listing in
                        appRow(listing)
                        if listing.id != apps.last?.id {
                            Divider()
                                .padding(.leading, 76)
                                .opacity(0.35)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                }
                .padding(.horizontal)
            }
        }
    }

    private func appRow(_ listing: GroupedAppListing) -> some View {
        DiscoverAppListingRow(
            listing: listing,
            sources: sources,
            manager: manager,
            onSelect: { selection = listing },
            onRequestDownload: onRequestDownload,
            onRequestInstall: onRequestInstall,
            onCancel: { cancelDownload(for: listing) }
        )
    }

    private func cancelDownload(for listing: GroupedAppListing) {
        guard let url = listing.apps.first?.downloadURL,
              let download = manager.downloads.first(where: { $0.remoteURL == url }) else {
            return
        }
        manager.cancel(download.id)
    }
}

private struct DiscoverAppListingRow: View {
    let listing: GroupedAppListing
    let sources: [StoredRepoSource]
    let manager: DownloadManager
    let onSelect: () -> Void
    let onRequestDownload: (AppPackage) -> Void
    let onRequestInstall: (AppPackage, StoreInstallMode) -> Void
    let onCancel: () -> Void

    private var package: AppPackage? { listing.apps.first }

    private var stage: OneViewInstallButton.Stage {
        guard let url = package?.downloadURL else {
            return .unavailable("This source does not provide a downloadable archive.")
        }
        return OneViewInstallButton.Stage(download: manager.downloads.first { $0.remoteURL == url })
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    artwork
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(package?.name ?? listing.bundleIdentifier)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(
                            listing.sourceCount > 1
                                ? "Version \(package?.version ?? "Unknown") · \(listing.sourceCount) sources"
                                : "Version \(package?.version ?? "Unknown")"
                        )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        trustedSourceBadge
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(package?.name ?? listing.bundleIdentifier)
            .accessibilityIdentifier("discover.app.\(listing.bundleIdentifier)")
            acquisitionButton
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 4)
        .contextMenu {
            if let package, let url = package.downloadURL, !url.isFileURL {
                ForEach(StoreInstallMode.allCases) { mode in
                    Button(mode.title, systemImage: mode.symbol) {
                        onRequestInstall(package, mode)
                    }
                }
                Button("Copy IPA Link", systemImage: "link") {
                    UIPasteboard.general.string = url.absoluteString
                }
            }
            if listing.apps.count > 1 {
                Button("Choose Version or Source", systemImage: "list.bullet.rectangle", action: onSelect)
            }
            Button("View Details", systemImage: "info.circle", action: onSelect)
        }
    }

    @ViewBuilder
    private var acquisitionButton: some View {
        if stage.isDownloading {
            Button(action: onCancel) {
                Label("Cancel", systemImage: "xmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.red.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
        } else {
            Button {
                if stage.isCompleted {
                    onSelect()
                } else if let package {
                    onRequestDownload(package)
                }
            } label: {
                Text(stage.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!stage.isActionable)
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let url = package?.iconURL {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                SkeletonShimmerView(cornerRadius: 12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            Image(systemName: "app.fill")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder
    private var trustedSourceBadge: some View {
        if let sourceID = package?.sourceID,
           let source = sources.first(where: { $0.id == sourceID }) {
            let health = SourceHealthState(source: source)
            if health != .current {
                Image(systemName: health.symbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(health.tint)
                    .accessibilityLabel(health.title)
            }
        }
    }
}

struct DiscoverAdaptiveGradient: View {
    let seed: String
    let iconURL: URL?

    private var hue: Double {
        let total = seed.utf8.reduce(0) { ($0 + Int($1)) % 255 }
        return Double(total) / 255
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LinearGradient(
                colors: [
                    Color(hue: hue, saturation: 0.72, brightness: 0.56),
                    Color(
                        hue: (hue + 0.15).truncatingRemainder(dividingBy: 1),
                        saturation: 0.78,
                        brightness: 0.34
                    )
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let iconURL {
                AsyncImage(url: iconURL) { image in
                    image.resizable().scaledToFill().blur(radius: 25)
                } placeholder: {
                    Color.clear
                }
                .frame(width: 190, height: 190)
                .opacity(0.2)
                .offset(x: 56, y: -46)
            }
        }
        .clipped()
    }
}
