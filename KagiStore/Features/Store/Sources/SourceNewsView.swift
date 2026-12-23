//
//  SourceNewsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Browse every feed's own news items, keeping publisher provenance rather
/// than flattening stories into an indistinguishable global list.
struct SourceNewsView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @State private var searchText = ""

    private var sourcesWithNews: [AppSource] {
        sourceStore.catalog.sources.filter { source in
            source.news.contains { matches($0, source: source) }
        }
    }

    var body: some View {
        AnyView(
            List {
                Section {
                    SearchBarView(text: $searchText, placeholder: "Search source news")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                if sourcesWithNews.isEmpty {
                    ContentUnavailableView(
                        "No source news",
                        systemImage: "newspaper",
                        description: Text("Enabled sources have not published news items yet. Refresh sources to check for updates."))
                } else {
                    ForEach(sourcesWithNews, id: \.id) { source in
                        Section {
                            ForEach(source.news.filter { matches($0, source: source) }) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.title)
                                        .font(.headline)
                                    if let caption = item.caption, !caption.isEmpty {
                                        Text(caption)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                    HStack(spacing: 8) {
                                        if let date = item.date {
                                            Text(date, style: .date)
                                                .font(.caption)
                                                .foregroundStyle(.tertiary)
                                        }
                                        if let appIdentifier = item.appIdentifier {
                                            Text(appIdentifier)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                        }
                                        if let url = item.url {
                                            Link("Read more", destination: url)
                                                .font(.caption.weight(.medium))
                                        }
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        } header: {
                            HStack {
                                Text(source.name)
                                Spacer()
                                Text("\(source.news.filter { matches($0, source: source) }.count)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Source News")
            .navigationBarTitleDisplayMode(.inline)
        )
    }

    private func matches(_ item: SourceNewsItem, source: AppSource) -> Bool {
        guard !searchText.isEmpty else { return true }
        return item.title.localizedCaseInsensitiveContains(searchText)
            || item.caption?.localizedCaseInsensitiveContains(searchText) == true
            || source.name.localizedCaseInsensitiveContains(searchText)
            || item.appIdentifier?.localizedCaseInsensitiveContains(searchText) == true
    }
}
