// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit

struct DiscoverAppShelf: View {
    let title: String
    let listings: [GroupedAppListing]
    let sources: [StoredRepoSource]
    let manager: DownloadManager
    let onRequestDownload: (AppPackage) -> Void
    let onRequestInstall: (AppPackage, StoreInstallMode) -> Void
    let onSendToContainer: (GroupedAppListing) -> Void
    @Binding var selection: GroupedAppListing?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                KagiTabSectionHeading(title)
                Spacer()
                Text("\(DiscoverListingDeduplicator.unique(listings).count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(DiscoverListingDeduplicator.unique(listings)) { listing in
                        shelfCard(listing)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    // SwiftUI card composition is kept cohesive to preserve its accessibility and action layout.
    // swiftlint:disable:next function_body_length
    private func shelfCard(_ listing: GroupedAppListing) -> some View {
        let package = listing.apps.first
        let stage: OneViewInstallButton.Stage
        if let url = package?.downloadURL, !url.isFileURL {
            let download = manager.downloads.first { $0.remoteURL == url }
            stage = OneViewInstallButton.Stage(download: download)
        } else {
            stage = .unavailable("This source does not provide a downloadable archive.")
        }
        return VStack(alignment: .leading, spacing: 9) {
            Button { selection = listing } label: {
                VStack(alignment: .leading, spacing: 8) {
                    ProductAppIcon(url: package?.iconURL, seed: listing.bundleIdentifier)
                        .frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    Text(package?.name ?? listing.bundleIdentifier)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle(for: listing, package: package))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    trustedBadge(package)
                }
                .frame(width: 136, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
            HStack {
                Spacer(minLength: 0)
                if case .downloading = stage {
                    OneViewInstallCompactButton(
                        stage: stage,
                        install: { if let package { onRequestDownload(package) } },
                        cancel: { cancelDownload(for: listing) }
                    )
                } else {
                    Button {
                        if stage.isCompleted {
                            selection = listing
                        } else if let package {
                            onRequestDownload(package)
                        }
                    } label: {
                        Text(stage.title)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.tint.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!stage.isActionable)
                }
            }
        }
        .padding(11)
        .frame(width: 168, alignment: .leading)
        .crystalSurface(cornerRadius: 20, tint: AppTheme.accent)
    }

    @ViewBuilder
    private func trustedBadge(_ package: AppPackage?) -> some View {
        if let sourceID = package?.sourceID, let source = sources.first(where: { $0.id == sourceID }) {
            let health = SourceHealthState(source: source)
            if health != .current {
                Image(systemName: health.symbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(health.tint)
                    .accessibilityLabel(health.title)
            }
        }
    }

    private func subtitle(for listing: GroupedAppListing, package: AppPackage?) -> String {
        let version = package?.version ?? "Unknown version"
        return listing.sourceCount > 1
            ? "Version \(version) · \(listing.sourceCount) sources"
            : "Version \(version)"
    }

    private func cancelDownload(for listing: GroupedAppListing) {
        guard let url = listing.apps.first?.downloadURL,
              let download = manager.downloads.first(where: { $0.remoteURL == url }) else {
            return
        }
        manager.cancel(download.id)
    }
}
