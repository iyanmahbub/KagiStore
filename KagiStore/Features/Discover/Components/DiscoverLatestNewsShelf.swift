// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

struct DiscoverLatestNewsShelf: View {
    let items: [StoredRepoNews]

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Latest from Sources")
                        .font(.title2.bold())
                    Spacer()
                    Text("\(items.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(items.prefix(8)) { item in
                            newsCard(item)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    @ViewBuilder
    private func newsCard(_ item: StoredRepoNews) -> some View {
        if let url = item.url, url.scheme?.lowercased() == "https" {
            Link(destination: url) { cardContent(item) }
                .buttonStyle(.plain)
        } else {
            cardContent(item)
        }
    }

    private func cardContent(_ item: StoredRepoNews) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(item.sourceName, systemImage: "antenna.radiowaves.left.and.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tint)
                .lineLimit(1)
            Text(item.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
            if let detail = item.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let date = item.date {
                Text(date.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: 218, height: 126, alignment: .topLeading)
        .padding(13)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }
}
