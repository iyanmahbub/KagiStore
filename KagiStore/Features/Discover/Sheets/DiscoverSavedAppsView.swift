// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Storage
import SwiftUI

struct DiscoverSavedAppsView: View {
    let title: String
    let listings: [GroupedAppListing]
    let allListings: [GroupedAppListing]
    let container: AppContainer
    let manager: DownloadManager
    let usesCellular: Bool
    let requestDownload: (AppPackage) -> Void
    let remove: (String) -> Void

    var body: some View {
        NavigationStack {
            List {
                if listings.isEmpty {
                    ContentUnavailableView(
                        title,
                        systemImage: "bookmark",
                        description: Text("Apps you save from Discover will appear here.")
                    )
                } else {
                    ForEach(listings) { listing in
                        NavigationLink {
                            AppDetailView(
                                listing: listing,
                                container: container,
                                manager: manager,
                                relatedListings: allListings,
                                usesCellular: usesCellular,
                                requestDownload: requestDownload
                            )
                        } label: {
                            savedAppRow(listing)
                        }
                        .contextMenu {
                            Button("Remove from \(title)", systemImage: "bookmark.slash") {
                                remove(listing.bundleIdentifier)
                            }
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func savedAppRow(_ listing: GroupedAppListing) -> some View {
        let package = listing.apps.first
        return HStack(spacing: 12) {
            ProductAppIcon(url: package?.iconURL, seed: listing.bundleIdentifier)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(package?.name ?? listing.bundleIdentifier)
                    .font(.subheadline.weight(.semibold))
                Text("\(package?.version ?? "Unknown") · \(listing.sourceCount) sources")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}
