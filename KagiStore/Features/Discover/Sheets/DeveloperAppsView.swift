// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Storage
import SwiftUI

struct DeveloperAppsView: View {
    let name: String
    let listings: [GroupedAppListing]
    let container: AppContainer
    let manager: DownloadManager
    let relatedListings: [GroupedAppListing]
    let usesCellular: Bool
    let requestDownload: ((AppPackage) -> Void)?
    let requestInstall: ((AppPackage, StoreInstallMode) -> Void)?

    var body: some View {
        List {
            if listings.isEmpty {
                ContentUnavailableView(
                    "No other apps found",
                    systemImage: "person.crop.rectangle.stack",
                    description: Text("No additional listings from this developer are cached yet.")
                )
            } else {
                ForEach(listings) { listing in
                    NavigationLink {
                        AppDetailView(
                            listing: listing,
                            container: container,
                            manager: manager,
                            relatedListings: relatedListings,
                            usesCellular: usesCellular,
                            requestDownload: requestDownload,
                            requestInstall: requestInstall
                        )
                    } label: {
                        developerRow(listing)
                    }
                }
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func developerRow(_ listing: GroupedAppListing) -> some View {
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
