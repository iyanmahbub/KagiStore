// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

extension SourcesRootView {
    @ViewBuilder
    var newsRows: some View {
        if uniqueNews.isEmpty {
            Section {
                ContentUnavailableView(
                    "No news yet",
                    systemImage: "newspaper",
                    description: Text("Refresh a source to pull its release notes.")
                )
            }
        } else {
            Section {
                ForEach(uniqueNews) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.subheadline.weight(.semibold))
                        if let detail = item.detail, !detail.isEmpty {
                            Text(detail).font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 6) {
                            Text(item.sourceName)
                            if let date = item.date {
                                Text("·")
                                Text(date, format: .dateTime.month(.abbreviated).day())
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    }
                }
            } header: { Text("Across \(Set(uniqueNews.map(\.sourceID)).count) source(s)") }
        }
    }

    func trustLabel(for source: StoredRepoSource) -> String {
        if source.isVerifiedOfficial == true { return "Verified Official" }
        return source.url.host?.lowercased() == "github.com" ? "GitHub Release" : "Community"
    }
}
