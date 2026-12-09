// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

/// Editorial feature cards with source attribution, artwork, and a live install affordance.
struct DiscoverHeroCarousel: View {
    let listings: [GroupedAppListing]
    let sources: [StoredRepoSource]
    let manager: DownloadManager
    @Binding var selection: GroupedAppListing?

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
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(listings) { listing in
                            featuredCard(listing)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    private func featuredCard(_ listing: GroupedAppListing) -> some View {
        let package = listing.apps.first
        let sourceName = package.flatMap { item in sources.first { $0.id == item.sourceID }?.name } ?? "Your Sources"
        return VStack(alignment: .leading, spacing: 12) {
            Text("FEATURED BY \(sourceName.uppercased())")
                .font(.caption2.weight(.bold))
                .tracking(1.1)
                .lineLimit(1)
            featuredSummary(for: listing, package: package)
            featuredFooter(for: listing)
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(width: 325, height: 220, alignment: .leading)
        .background { featuredBackground(iconURL: package?.iconURL) }
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(.white.opacity(0.16))
        }
    }

    private func featuredSummary(for listing: GroupedAppListing, package: AppPackage?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Button { selection = listing } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(package?.name ?? listing.bundleIdentifier)
                        .font(.title2.bold())
                        .lineLimit(2)
                    Text(listing.availabilityDescription)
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
                Image(systemName: "app.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.72))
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
        }
    }

    private func featuredFooter(for listing: GroupedAppListing) -> some View {
        HStack {
            Text("\(listing.sourceCount) source\(listing.sourceCount == 1 ? "" : "s")")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.white.opacity(0.16), in: Capsule())
            Spacer()
            OneViewInstallButton(
                stage: installStage(for: listing),
                install: { enqueue(listing) },
                cancel: { cancelDownload(for: listing) },
                open: { selection = listing }
            )
        }
    }

    private func featuredBackground(iconURL: URL?) -> some View {
        ZStack(alignment: .topTrailing) {
            heroGradient
            if let iconURL {
                AsyncImage(url: iconURL) { image in
                    image.resizable().scaledToFill().blur(radius: 24)
                } placeholder: {
                    Color.clear
                }
                .frame(width: 180, height: 180)
                .opacity(0.22)
                .offset(x: 48, y: -38)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    @ViewBuilder
    private var heroGradient: some View {
        if #available(iOS 18.0, *) {
            MeshGradient(
                width: 2,
                height: 2,
                points: [
                    SIMD2<Float>(0, 0), SIMD2<Float>(1, 0),
                    SIMD2<Float>(0, 1), SIMD2<Float>(1, 1)
                ],
                colors: [.indigo, .blue, .teal, .purple]
            )
        } else {
            LinearGradient(
                colors: [.indigo, .blue, .teal],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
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
        guard let package = listing.apps.first, let url = package.downloadURL else { return }
        manager.enqueue(name: package.name, from: url)
    }

    private func cancelDownload(for listing: GroupedAppListing) {
        guard let url = listing.apps.first?.downloadURL,
              let download = manager.downloads.first(where: { $0.remoteURL == url }) else {
            return
        }
        manager.cancel(download.id)
    }
}

/// Compact horizontal cards for release notes and source announcements.
struct DiscoverNewsStrip: View {
    let items: [StoredRepoNews]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("News & Announcements")
                .font(.title2.bold())
                .padding(.horizontal)
            if items.isEmpty {
                Text("Updates from your sources will appear here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(items.prefix(8)) { item in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(item.sourceName.uppercased())
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.tint)
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(2)
                                Text(item.date?.formatted(date: .abbreviated, time: .omitted) ?? "Announcement")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 210, height: 105, alignment: .leading)
                            .padding(12)
                            .background(.background, in: RoundedRectangle(cornerRadius: 16))
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
}

/// Deduplicated app rows with source-count badges and direct download actions.
struct DiscoverAppListingSection: View {
    let title: String
    let apps: [GroupedAppListing]
    let manager: DownloadManager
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
                        if listing.id != apps.last?.id { Divider().padding(.leading, 76) }
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private func appRow(_ listing: GroupedAppListing) -> some View {
        let package = listing.apps.first
        let stage = installStage(for: listing)
        return HStack(spacing: 12) {
            Button { selection = listing } label: {
                HStack(spacing: 12) {
                    appArtwork(package?.iconURL)
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(package?.name ?? listing.bundleIdentifier)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(
                            "\(package?.version ?? "Unknown") · \(listing.sourceCount) source"
                                + (listing.sourceCount == 1 ? "" : "s")
                        )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                if stage.isCompleted {
                    selection = listing
                } else {
                    enqueue(listing)
                }
            } label: {
                Text(stage.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!stage.isActionable)
        }
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private func appArtwork(_ url: URL?) -> some View {
        if let url {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: "app.fill").foregroundStyle(.tint)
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

    private func installStage(for listing: GroupedAppListing) -> OneViewInstallButton.Stage {
        guard let url = listing.apps.first?.downloadURL else {
            return .unavailable("This source does not provide a downloadable archive.")
        }
        return OneViewInstallButton.Stage(download: manager.downloads.first { $0.remoteURL == url })
    }

    private func enqueue(_ listing: GroupedAppListing) {
        guard let package = listing.apps.first, let url = package.downloadURL else { return }
        manager.enqueue(name: package.name, from: url)
    }
}
