//
//  FeaturedView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Displays apps that their source publishers explicitly mark as featured.
struct FeaturedView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @State private var selectedApp: StoreApp?
    var category: AppCategory? = nil

    var body: some View {
        List {
            let entries =
                category.map { sourceStore.catalog.editorial(category: $0).featured }
                ?? sourceStore.catalog.featuredEntries()
            if entries.isEmpty {
                ContentUnavailableView(
                    "No Featured Apps",
                    systemImage: "star",
                    description: Text("Featured picks appear here when a source publisher marks an app as featured."))
            } else {
                ForEach(entries, id: \.app.bundleIdentifier) { entry in
                    Button {
                        selectedApp = entry.app
                    } label: {
                        StoreAppRow(entry: entry)
                    }
                    .buttonStyle(.plain)
                    .storeAppActions(for: entry.app, sourceURL: entry.sources.first) {
                        selectedApp = entry.app
                    }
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
