//
//  ChartsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// A release-date-ordered shelf. KagiStore does not invent popularity scores
/// when feeds provide no download or rating metrics.
struct ChartsView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @State private var selectedApp: StoreApp?
    var category: AppCategory? = nil

    var body: some View {
        List {
            let entries =
                category.map { Array(sourceStore.catalog.editorial(category: $0).recent.prefix(50)) }
                ?? sourceStore.catalog.recentlyUpdatedEntries()
            if entries.isEmpty {
                ContentUnavailableView(
                    "No Dated Releases",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Apps appear here when their source feeds publish a release date."))
            } else {
                ForEach(entries.indices, id: \.self) { index in
                    let entry = entries[index]
                    Button {
                        selectedApp = entry.app
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .font(.title3.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .frame(width: 32, alignment: .trailing)
                            StoreAppRow(entry: entry)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .storeAppActions(for: entry.app, sourceURL: entry.sources.first) {
                        selectedApp = entry.app
                    }
                    .accessibilityLabel(
                        "\(index + 1). \(entry.app.name), updated \(entry.newestVersion?.date?.formatted(date: .abbreviated, time: .omitted) ?? "date unavailable")"
                    )
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.backdrop)
        .sheet(item: $selectedApp) { app in
            AppDetailsView(app: app)
                .kagiEnvironment()
        }
    }
}
