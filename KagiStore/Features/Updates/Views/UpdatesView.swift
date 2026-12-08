// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

/// Updates domain entry point: version comparison, skip/hold policy, and batch updates.
public enum UpdatesFeature {
    /// Manual policy controls available per app.
    public enum PolicyAction: String, Identifiable {
        case skipVersion, hold, clear

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .skipVersion: "Skip this version"
            case .hold: "Hold updates"
            case .clear: "Clear policy"
            }
        }
        public var symbol: String {
            switch self {
            case .skipVersion: "arrow.uturn.forward"
            case .hold: "pause.circle"
            case .clear: "arrow.counterclockwise"
            }
        }
    }
}

/// Update center driven by `AppUpdateTracker`.
struct UpdatesView: View {
    let container: AppContainer

    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]

    @State private var summary = AppUpdateTracker.Summary()
    @State private var showingHidden = false
    @State private var statusMessage: String?

    private var tracker: AppUpdateTracker { AppUpdateTracker() }

    private var visibleEntries: [AppUpdateTracker.Entry] {
        showingHidden ? summary.entries : summary.actionable
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: summary.badgeCount == 0 ? "checkmark.circle" : "arrow.down.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(summary.badgeCount == 0 ? .green : .accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.badgeCount == 0
                             ? "Up to date"
                             : "\(summary.badgeCount) update\(summary.badgeCount == 1 ? "" : "s") available")
                            .font(.headline)
                        Text("Compared against \(cachedApps.count) catalog entries from \(sources.count) sources.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
            }

            SelfUpdateSection()

            if !summary.actionable.isEmpty {
                Section {
                    Button {
                        updateAll()
                    } label: {
                        Label("Update All", systemImage: "arrow.down.circle")
                    }
                }
            }

            Section {
                Toggle("Show held and skipped apps", isOn: $showingHidden)
            }

            if visibleEntries.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No updates",
                        systemImage: "checkmark.seal",
                        description: Text("Refresh a source from Discover to check for new releases.")
                    )
                }
            } else {
                ForEach(visibleEntries) { entry in
                    Section {
                        UpdateDetailRow(entry: entry)
                        Menu {
                            Button {
                                tracker.skipVersion(entry.available?.version ?? "", for: entry.installed.id)
                                reload()
                            } label: {
                                Label(UpdatesFeature.PolicyAction.skipVersion.title,
                                      systemImage: UpdatesFeature.PolicyAction.skipVersion.symbol)
                            }
                            Button {
                                tracker.setHeld(true, for: entry.installed.id)
                                reload()
                            } label: {
                                Label(UpdatesFeature.PolicyAction.hold.title,
                                      systemImage: UpdatesFeature.PolicyAction.hold.symbol)
                            }
                            Button(role: .destructive) {
                                tracker.clearPolicy(for: entry.installed.id)
                                reload()
                            } label: {
                                Label(UpdatesFeature.PolicyAction.clear.title,
                                      systemImage: UpdatesFeature.PolicyAction.clear.symbol)
                            }
                        } label: {
                            Label("Update Policy", systemImage: "slider.horizontal.3")
                        }
                    }
                }
            }
        }
        .navigationTitle("Updates")
        .task { reload() }
        .refreshable { reload() }
        .alert("Updates", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func reload() {
        summary = tracker.summary(installed: libraryApps, catalog: cachedApps, sources: sources)
    }

    private func updateAll() {
        let packages = tracker.updatesToEnqueue(from: summary)
        guard !packages.isEmpty else {
            statusMessage = "None of the pending updates include a download URL."
            return
        }
        for package in packages {
            guard let url = package.downloadURL else { continue }
            container.downloads.enqueue(name: package.name, from: url)
        }
        statusMessage = "Queued \(packages.count) download\(packages.count == 1 ? "" : "s")."
    }
}
