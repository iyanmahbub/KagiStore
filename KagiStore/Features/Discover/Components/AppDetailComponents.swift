// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit

struct ProductAppIcon: View {
    let url: URL?
    let seed: String

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                DiscoverAdaptiveGradient(seed: seed, iconURL: url)
                if let url {
                    DownsampledRemoteImage(url: url, pixelSize: geometry.size) { image in
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            Image(systemName: "app.fill")
                                .font(.largeTitle)
                                .foregroundStyle(.white.opacity(0.8))
                        }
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

    private let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 2), count: 5)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            metric("VERSION", value: package.version)
            metric("RATING", value: package.rating.map { String(format: "%.1f ★", $0) } ?? "—")
            metric("SOURCES", value: "\(sourceCount)")
            metric("SIZE", value: package.fileSizeBytes.map(fileSize) ?? "—")
            metric("MIN iOS", value: package.minimumOSVersion ?? "—")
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
    let onSelect: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Screenshots")
                .font(.title3.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(Array(urls.enumerated()), id: \.offset) { entry in
                        Button { onSelect(entry.element) } label: {
                            DownsampledRemoteImage(
                                url: entry.element,
                                pixelSize: CGSize(width: 224, height: 380)
                            ) { image in
                                if let image {
                                    Image(uiImage: image).resizable().scaledToFill()
                                } else {
                                    SkeletonShimmerView(cornerRadius: 14)
                                }
                            }
                            .frame(width: 224, height: 380)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Preview screenshot \(entry.offset + 1)")
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .accessibilityLabel("App screenshots")
            .accessibilityHint("Tap a screenshot to view it full screen")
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
