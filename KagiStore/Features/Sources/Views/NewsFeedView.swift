// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage
import SwiftData
import SwiftUI

struct NewsFeedView: View {
    let items: [StoredRepoNews]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Latest News").font(.title2.bold()).padding(.horizontal)
            if items.isEmpty {
                Text("Release notes from all your sources appear here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.headline)
                        HStack {
                            Text(item.sourceName)
                            if let date = item.date { Text("· \(date, style: .date)") }
                        }.font(.caption).foregroundStyle(.secondary)
                        if let detail = item.detail, !detail.isEmpty { Text(detail).font(.subheadline).lineLimit(3) }
                    }.padding(.horizontal).padding(.vertical, 4)
                }
            }
        }
    }
}
