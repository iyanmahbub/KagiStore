// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Network
import Storage
import SwiftData
import SwiftUI

struct AppDetailView: View {
    let listing: GroupedAppListing
    @Bindable var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @Query private var sources: [StoredRepoSource]
    @State private var selectedVersion: AppPackage?

    private var current: AppPackage { selectedVersion ?? listing.apps.first ?? AppPackage(name: listing.bundleIdentifier,
                                                                                          bundleIdentifier: listing.bundleIdentifier,
                                                                                          version: "Unknown") }

    var body: some View {
        Form {
            Section {
                Label(current.name, systemImage: "app.fill").font(.title2.bold())
                Text(current.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                Text("Version \(current.version)")
            }
            if listing.apps.count > 1 {
                Section("Available from \(listing.sourceCount) sources") {
                    Picker("Source version", selection: $selectedVersion) {
                        ForEach(listing.apps) { app in
                            Text("\(app.version) · \(sourceLabel(app))").tag(Optional(app))
                        }
                    }
                }
            }
            Section {
                Button {
                    if let url = current.downloadURL { manager.enqueue(name: current.name, from: url) }
                } label: {
                    Label("Download IPA", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .disabled(current.downloadURL == nil)
            }
        }
        .navigationTitle("App Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        .onAppear { selectedVersion = listing.apps.first }
    }

    private func sourceLabel(_ app: AppPackage) -> String {
        guard let id = app.sourceID, let source = sources.first(where: { $0.id == id }) else {
            return "Repository"
        }
        return source.name
    }
}
