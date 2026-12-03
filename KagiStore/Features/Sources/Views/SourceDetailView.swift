// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Storage
import SwiftData
import SwiftUI

struct SourceDetailView: View {
    @Query(sort: \StoredDiscoverApp.name) private var apps: [StoredDiscoverApp]
    let source: StoredRepoSource
    var body: some View {
        List(apps.filter { $0.sourceID == source.id }) { app in
            VStack(alignment: .leading) {
                Text(app.name).font(.headline)
                Text("\(app.version) · \(app.bundleIdentifier)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .overlay {
            if apps.filter({ $0.sourceID == source.id }).isEmpty {
                ContentUnavailableView("No cached apps",
                                       systemImage: "shippingbox",
                                       description: Text("Refresh this source while online to load its catalog."))
            }
        }
        .navigationTitle(source.name)
    }
}
