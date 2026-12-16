// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit

struct RepoNewsStoryView: View {
    let story: StoredRepoNews
    let listings: [GroupedAppListing]
    let container: AppContainer
    let manager: DownloadManager
    let usesCellular: Bool
    let onRequestDownloads: ([AppPackage]) -> Void

    private var attachments: [GroupedAppListing] {
        var identifiers = Set(story.appBundleIdentifiers ?? [])
        if let identifier = story.appBundleIdentifier { identifiers.insert(identifier) }
        let normalized = Set(identifiers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return listings.filter { normalized.contains($0.bundleIdentifier.lowercased()) }
    }

    private var attachedPackages: [AppPackage] {
        attachments.compactMap { $0.apps.first }.filter { $0.downloadURL != nil }
    }

    private var shareText: String {
        [story.title, story.detail, story.url?.absoluteString]
            .compactMap { $0 }
            .joined(separator: "\n\n")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                storyHeader
                if let detail = story.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.body)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                } else {
                    Text("This source did not provide additional story text.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                if let url = story.url {
                    Link(destination: url) {
                        Label("Open original source", systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                if !attachments.isEmpty {
                    appAttachments
                }
            }
            .padding(20)
        }
        .background(AppTheme.backgroundGradient.ignoresSafeArea())
        .navigationTitle("Story")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: shareText) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share story")
            }
        }
    }

    private var storyHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(story.sourceName, systemImage: "newspaper.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
            Text(story.title)
                .font(.largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)
            if let date = story.date {
                Text(date.formatted(date: .long, time: .omitted))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var appAttachments: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Apps in this story")
                    .font(.title3.bold())
                Spacer()
                if attachedPackages.count > 1 {
                    Button("Get All") { onRequestDownloads(attachedPackages) }
                        .font(.subheadline.weight(.semibold))
                        .disabled(attachedPackages.isEmpty)
                }
            }
            ForEach(attachments) { listing in
                attachmentRow(listing)
            }
        }
    }

    private func attachmentRow(_ listing: GroupedAppListing) -> some View {
        let package = listing.apps.first
        return NavigationLink {
            AppDetailView(
                listing: listing,
                container: container,
                manager: manager,
                relatedListings: listings,
                usesCellular: usesCellular,
                requestDownload: { package in onRequestDownloads([package]) }
            )
        } label: {
            HStack(spacing: 12) {
                appArtwork(package?.iconURL)
                VStack(alignment: .leading, spacing: 3) {
                    Text(package?.name ?? listing.bundleIdentifier)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("\(package?.version ?? "Unknown") · \(listing.sourceCount) sources")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if package?.downloadURL != nil {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)
                }
            }
            .padding(10)
            .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func appArtwork(_ url: URL?) -> some View {
        if let url {
            DownsampledRemoteImage(url: url, pixelSize: CGSize(width: 44, height: 44)) { image in
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    SkeletonShimmerView(cornerRadius: 11)
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        } else {
            Image(systemName: "app.fill")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
        }
    }
}
