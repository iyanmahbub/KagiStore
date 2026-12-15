// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage
import SwiftData
import SwiftUI

struct AppStoreCard: View {
    let listing: GroupedAppListing
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProductAppIcon(url: listing.apps.first?.iconURL, seed: listing.bundleIdentifier)
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(listing.apps.first?.name ?? listing.bundleIdentifier).font(.headline).lineLimit(1)
            Text(listing.availabilityDescription).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 160, alignment: .leading)
    }
}
