// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Storage
import SwiftData
import SwiftUI

struct AppStoreCard: View {
    let listing: GroupedAppListing
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 18).fill(LinearGradient(colors: [.purple.opacity(0.7), .blue.opacity(0.8)],
                                                                                                                startPoint: .topLeading,
                                                                                                                endPoint: .bottomTrailing))
                .overlay { Image(systemName: "app.fill").font(.largeTitle).foregroundStyle(.white) }
                .frame(width: 132, height: 112)
            Text(listing.apps.first?.name ?? listing.bundleIdentifier).font(.headline).lineLimit(1)
            Text(listing.availabilityDescription).font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 132, alignment: .leading)
    }
}
