// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

struct ProductAppIcon: View {
    let url: URL?
    let seed: String

    var body: some View {
        ZStack {
            DiscoverAdaptiveGradient(seed: seed, iconURL: url)
            if let url {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "app.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.8))
                }
            } else {
                Image(systemName: "app.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.24))
        }
    }
}

struct ProductBadge: View {
    let title: String
    let symbol: String
    let tint: Color

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .foregroundStyle(tint)
            .background(tint.opacity(0.11), in: Capsule())
    }
}

struct AppMetadataStrip: View {
    let package: AppPackage
    let sourceCount: Int

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                metric("VERSION", value: package.version)
                Divider().frame(height: 36)
                metric("RATING", value: package.rating.map { String(format: "%.1f ★", $0) } ?? "—")
                Divider().frame(height: 36)
                metric("SOURCES", value: "\(sourceCount)")
                Divider().frame(height: 36)
                metric("SIZE", value: package.fileSizeBytes.map(fileSize) ?? "—")
                Divider().frame(height: 36)
                metric("MINIMUM iOS", value: package.minimumOSVersion ?? "—")
                Divider().frame(height: 36)
                metric("DEVELOPER", value: package.developerName ?? "—")
                Divider().frame(height: 36)
                metric("PUBLISHED", value: package.releaseDate.map(shortDate) ?? "—")
            }
            .frame(minWidth: 700)
        }
        .padding(.vertical, 12)
        .crystalSurface(cornerRadius: 18, tint: AppTheme.accent)
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(spacing: 5) {
            Text(title)
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .tracking(0.5)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 3)
    }

    private func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }
}

struct ProductTextSection: View {
    let title: String
    let text: String?

    var body: some View {
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.title3.bold())
                Text(text)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
            }
        }
    }
}

struct AppScreenshotStrip: View {
    let urls: [URL]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Screenshots")
                .font(.title3.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(urls.prefix(3).enumerated()), id: \.offset) { entry in
                        AsyncImage(url: entry.element) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            SkeletonShimmerView(cornerRadius: 14)
                        }
                        .frame(width: 104, height: 172)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08))
                        }
                    }
                }
            }
        }
    }
}

struct AppProductShelf<Destination: View>: View {
    let title: String
    let listings: [GroupedAppListing]
    let destination: (GroupedAppListing) -> Destination

    init(
        title: String,
        listings: [GroupedAppListing],
        @ViewBuilder destination: @escaping (GroupedAppListing) -> Destination
    ) {
        self.title = title
        self.listings = listings
        self.destination = destination
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title3.bold())
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(listings) { listing in
                        NavigationLink {
                            destination(listing)
                        } label: {
                            shelfCard(listing)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private func shelfCard(_ listing: GroupedAppListing) -> some View {
        let package = listing.apps.first
        return VStack(alignment: .leading, spacing: 8) {
            ProductAppIcon(url: package?.iconURL, seed: listing.bundleIdentifier)
                .frame(width: 112, height: 112)
            Text(package?.name ?? listing.bundleIdentifier)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(.primary)
            Text("\(package?.version ?? "Unknown") · \(listing.sourceCount) sources")
                .font(.caption2)
                .lineLimit(1)
                .foregroundStyle(.secondary)
        }
        .frame(width: 132, alignment: .leading)
        .padding(10)
        .crystalSurface(cornerRadius: 18, tint: AppTheme.accent)
    }
}
