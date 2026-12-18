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
    let onSendToContainer: (GroupedAppListing) -> Void
    @Binding var selection: GroupedAppListing?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedPage = 0

    var body: some View {
        Group {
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
                        featuredCard(entry.element)
                            .padding(.horizontal, 16)
                            .tag(entry.offset)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .accessibilityLabel("Featured apps")
                .accessibilityValue("Page \(min(selectedPage + 1, listings.count)) of \(listings.count)")
                .accessibilityHint("Swipe to browse featured apps")
                .frame(height: 218)
                .overlay(alignment: .bottom) {
                    pageIndicator
                        .padding(.bottom, 11)
                }
                .onChange(of: listings.count) { _, count in
                    selectedPage = min(selectedPage, max(0, count - 1))
                }
            }
        }
    }

    private var pageIndicator: some View {
        HStack(spacing: 7) {
            ForEach(listings.indices, id: \.self) { index in
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { selectedPage = index }
                } label: {
                    Circle()
                        .fill(index == selectedPage ? Color.white : Color.white.opacity(0.34))
                        .frame(width: index == selectedPage ? 7 : 6, height: index == selectedPage ? 7 : 6)
                        .frame(width: 12, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Featured page \(index + 1)")
                .accessibilityAddTraits(index == selectedPage ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func featuredCard(_ listing: GroupedAppListing) -> some View {
        let package = listing.apps.first
        let sourceName = package.flatMap { item in sources.first { $0.id == item.sourceID }?.name } ?? "Your Sources"
        let sourceCountLabel = listing.sourceCount == 1 ? "source" : "sources"
        return VStack(alignment: .leading, spacing: 0) {
            Text("FEATURED BY \(sourceName.uppercased())")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)

            Spacer(minLength: 8)

            HStack(alignment: .center, spacing: 12) {
                Button { selection = listing } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(package?.name ?? listing.bundleIdentifier)
                            .font(.title2.weight(.bold))
                            .lineLimit(1)
                            .foregroundStyle(.white)
                        Text("\(listing.sourceCount) \(sourceCountLabel) · v\(package?.version ?? "?")")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.74))
                            .lineLimit(1)
                        Text(featuredDescription(for: package))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                VStack(spacing: 12) {
                    featuredArtwork(package?.iconURL)
                    featuredAction(for: listing)
                }
            }

            Spacer(minLength: 18)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.top, 17)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity)
        .frame(height: 204, alignment: .leading)
        .background {
            DiscoverAdaptiveGradient(seed: listing.bundleIdentifier, iconURL: package?.iconURL)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        }
        .contextMenu {
            if let package, let url = package.downloadURL, !url.isFileURL {
                Button("Download & Sign", systemImage: "signature") {
                    onRequestInstall(package, .downloadAndSign)
                }
                Button("Send to Container", systemImage: "shippingbox") {
                    onSendToContainer(listing)
                }
                ForEach(StoreInstallMode.allCases.filter { $0 != .downloadAndSign }) { mode in
                    Button(mode.title, systemImage: mode.symbol) {
                        onRequestInstall(package, mode)
                    }
                }
                Button("Copy IPA Link", systemImage: "link") {
                    UIPasteboard.general.string = url.absoluteString
                }
            }
            Button("Choose Version / Source", systemImage: "list.bullet.rectangle") {
                selection = listing
            }
        }
    }

    private func featuredDescription(for package: AppPackage?) -> String {
        let text = package?.subtitle ?? package?.appDescription ?? package?.category
        if let text {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "Explore this app from your sources."
    }

    @ViewBuilder
    private func featuredArtwork(_ iconURL: URL?) -> some View {
        if let iconURL {
            DownsampledRemoteImage(url: iconURL, pixelSize: CGSize(width: 76, height: 76)) { image in
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    SkeletonShimmerView(cornerRadius: 17, tint: .white)
                }
            }
            .frame(width: 76, height: 76)
            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(.white.opacity(0.22))
            }
        } else {
            Image(systemName: "sparkles.rectangle.stack.fill")
                .font(.system(size: 40))
                .foregroundStyle(.white.opacity(0.78))
                .frame(width: 76, height: 76)
        }
    }

    @ViewBuilder
    private func featuredAction(for listing: GroupedAppListing) -> some View {
        let stage = installStage(for: listing)
        if case .available = stage {
            Button { enqueue(listing) } label: {
                Text("GET")
                    .font(.caption.weight(.bold))
                    .tracking(0.3)
                    .foregroundStyle(.white)
                    .frame(width: 78, height: 34)
                    .background(Color.blue, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Downloads and stages the archive for signing.")
        } else {
            OneViewInstallButton(
                stage: stage,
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
    let onSendToContainer: (GroupedAppListing) -> Void
    @Binding var selection: GroupedAppListing?
    var totalCount: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                KagiTabSectionHeading(title)
                if !apps.isEmpty {
                    Text("\(totalCount ?? apps.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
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
                                .padding(.leading, 72)
                                .opacity(0.35)
                        }
                    }
                }
                .padding(.horizontal, 16)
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
            onSendToContainer: onSendToContainer,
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
    let onSendToContainer: (GroupedAppListing) -> Void
    let onCancel: () -> Void

    private var package: AppPackage? { listing.apps.first }

    private var subtitle: String {
        let parts: [String?] = [
            package.map { "v\($0.version)" },
            package?.subtitle ?? package?.category ?? package?.developerName,
            listing.sourceCount > 1 ? "\(listing.sourceCount) sources" : nil
        ]
        let details = parts.compactMap { value -> String? in
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return details.isEmpty ? listing.bundleIdentifier : details.joined(separator: " · ")
    }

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
                        .frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(package?.name ?? listing.bundleIdentifier)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(subtitle)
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
                Button("Download & Sign", systemImage: "signature") {
                    onRequestInstall(package, .downloadAndSign)
                }
                Button("Send to Container", systemImage: "shippingbox") {
                    onSendToContainer(listing)
                }
                ForEach(StoreInstallMode.allCases.filter { $0 != .downloadAndSign }) { mode in
                    Button(mode.title, systemImage: mode.symbol) {
                        onRequestInstall(package, mode)
                    }
                }
                Button("Copy IPA Link", systemImage: "link") {
                    UIPasteboard.general.string = url.absoluteString
                }
            }
            Button("Choose Version / Source", systemImage: "list.bullet.rectangle", action: onSelect)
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
                Text(stage.title == "Get" ? "GET" : stage.title.uppercased())
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(stage.isActionable ? Color.white : Color.secondary)
                    .frame(minWidth: 72, minHeight: 34)
                    .background(
                        stage.isActionable ? Color.blue : Color.secondary.opacity(0.15),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .disabled(!stage.isActionable)
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let url = package?.iconURL {
            DownsampledRemoteImage(url: url, pixelSize: CGSize(width: 56, height: 56)) { image in
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    SkeletonShimmerView(cornerRadius: 12)
                }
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
                    Color(hue: hue, saturation: 0.42, brightness: 0.30),
                    Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.30, brightness: 0.19),
                    Color(red: 0.10, green: 0.11, blue: 0.12)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let iconURL {
                DownsampledRemoteImage(url: iconURL, pixelSize: CGSize(width: 190, height: 190)) { image in
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill().blur(radius: 25)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 190, height: 190)
                .opacity(0.2)
                .offset(x: 56, y: -46)
            }
        }
        .clipped()
    }
}
