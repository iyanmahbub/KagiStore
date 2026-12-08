// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Network
import Storage
import SwiftData
import SwiftUI

/// Selects a repository build, queues its IPA, and continues into Library signing.
struct AppDetailView: View {
    let listing: GroupedAppListing
    let container: AppContainer
    @Bindable var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @Query private var sources: [StoredRepoSource]
    @State private var selectedVersion: AppPackage?

    private var current: AppPackage {
        selectedVersion ?? listing.apps.first ?? AppPackage(
            name: listing.bundleIdentifier,
            bundleIdentifier: listing.bundleIdentifier,
            version: "Unknown"
        )
    }

    private var currentDownload: ManagedDownload? {
        guard let url = current.downloadURL, !url.isFileURL else { return nil }
        return manager.downloads.first { $0.remoteURL == url }
    }

    private var installStage: OneViewInstallButton.Stage {
        guard current.downloadURL?.isFileURL != true else {
            return .unavailable("This IPA is already in your local Library.")
        }
        guard current.downloadURL != nil else {
            return .unavailable("No downloadable IPA is available from this source.")
        }
        return OneViewInstallButton.Stage(download: currentDownload)
    }

    var body: some View {
        Form {
            Section("App") {
                Label(current.name, systemImage: "app.fill")
                    .font(.title2.bold())
                Text(current.bundleIdentifier)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
            Section("Install") {
                if current.downloadURL?.isFileURL == true {
                    NavigationLink {
                        LibraryView(container: container)
                    } label: {
                        Label("Open Library to sign or manage", systemImage: "signature")
                    }
                } else {
                    OneViewInstallButton(
                        stage: installStage,
                        install: queueCurrentArchive,
                        cancel: cancelCurrentDownload
                    )
                    .frame(maxWidth: .infinity, alignment: .center)
                    if currentDownload?.status == .completed {
                        NavigationLink {
                            LibraryView(container: container)
                        } label: {
                            Label("Open Library to sign this IPA", systemImage: "signature")
                        }
                    }
                }
            }
        }
        .navigationTitle("App Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { dismiss() }
            }
        }
        .onAppear { selectedVersion = listing.apps.first }
    }

    private func queueCurrentArchive() {
        guard let url = current.downloadURL else { return }
        _ = manager.enqueue(name: current.name, from: url)
    }

    private func cancelCurrentDownload() {
        guard let download = currentDownload else { return }
        manager.cancel(download.id)
    }

    private func sourceLabel(_ app: AppPackage) -> String {
        guard let id = app.sourceID, let source = sources.first(where: { $0.id == id }) else {
            return "Repository"
        }
        return source.name
    }
}
