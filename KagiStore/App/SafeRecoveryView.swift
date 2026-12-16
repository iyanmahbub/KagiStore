// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftData
import SwiftUI
import Foundation

struct SafeRecoveryView: View {
    let onContinue: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Query private var cachedApps: [StoredDiscoverApp]
    @Query private var cachedNews: [StoredRepoNews]
    @State private var statusMessage: String?
    @State private var isClearing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("KagiStore detected two launches that ended before the app stabilized.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Clear disposable cache or cached repository feeds, then continue. Signing certificates in Keychain and device pairing records are not changed.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: { Text("Safe Recovery") }

                Section {
                    Button(role: .destructive) {
                        clearCaches()
                    } label: {
                        Label(isClearing ? "Clearing…" : "Clear disposable cache", systemImage: "trash")
                    }
                    .disabled(isClearing)
                    Button(role: .destructive) {
                        clearFeedCache()
                    } label: {
                        Label("Clear cached repository feeds", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(isClearing)
                    Button("Continue to KagiStore", action: onContinue)
                        .buttonStyle(.borderedProminent)
                } header: { Text("Recovery actions") }

                if let statusMessage {
                    Section { Text(statusMessage) } header: { Text("Status") }
                }
            }
            .navigationTitle("Safe Recovery")
        }
    }

    @MainActor
    private func clearCaches() {
        guard !isClearing else { return }
        isClearing = true
        defer { isClearing = false }
        do {
            try StorageCleaner.clearCache()
            URLCache.shared.removeAllCachedResponses()
            statusMessage = "Disposable caches cleared. Certificates and pairing records were kept."
        } catch {
            statusMessage = "Could not clear disposable cache: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func clearFeedCache() {
        for app in cachedApps { modelContext.delete(app) }
        for item in cachedNews { modelContext.delete(item) }
        do {
            try modelContext.save()
            statusMessage = "Cached feed apps and news cleared. Configured sources remain saved."
        } catch {
            statusMessage = "Could not clear cached feeds: \(error.localizedDescription)"
        }
    }
}
