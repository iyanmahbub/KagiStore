//
//  StoreUpdatesButton.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// The App Store's "App Updates" corner control: the update glyph, a count of
/// apps that have a newer build in the catalog, and one tap to `UpdatesView`.
///
/// It replaces the refresh button these screens used to carry. Refresh is still
/// one gesture — pull down — and a second button that fetched the same catalog
/// competed with it; the corner is better spent on the thing the person can act
/// on.
///
/// The count is computed in a task keyed on the catalog revision and the library
/// size, never in `body`. Walking every library entry against every catalog
/// candidate on each render is exactly the kind of work that made scrolling
/// stutter.
struct StoreUpdatesButton: View {
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var sourceStore: SourceStore

    @State private var pendingCount = 0
    @State private var isPresentingUpdates = false

    /// Changes whenever the inputs to the count change: a new catalog, or any
    /// library write. Both stores bump a revision for every mutation, so this is
    /// two integer reads rather than a walk over the library.
    private struct CountKey: Hashable {
        let catalogRevision: UInt64
        let libraryRevision: UInt64
    }

    private var countKey: CountKey {
        CountKey(
            catalogRevision: sourceStore.catalogRevision,
            libraryRevision: libraryStore.revision)
    }

    var body: some View {
        Button {
            isPresentingUpdates = true
        } label: {
            Image(systemName: "arrow.down.app.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 36, height: 36)
                .background(Theme.card, in: Circle())
                .overlay(alignment: .topTrailing) {
                    if pendingCount > 0 {
                        Text(pendingCount > 99 ? "99+" : "\(pendingCount)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Theme.danger, in: Capsule())
                            .offset(x: 6, y: -4)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            pendingCount == 0
                ? Text("App Updates")
                : Text("App Updates, \(pendingCount) available")
        )
        .accessibilityIdentifier("store.appUpdates")
        .sheet(isPresented: $isPresentingUpdates) {
            UpdatesView()
                .kagiEnvironment()
        }
        .task(id: countKey) {
            await refreshPendingCount()
        }
    }

    /// One pass over the library, off the render path.
    @MainActor
    private func refreshPendingCount() async {
        let catalog = sourceStore.catalog
        let entries = libraryStore.entries
        let count = await Task.detached(priority: .utility) {
            entries.reduce(into: 0) { total, entry in
                guard !entry.updatesIgnored else { return }
                let result = UpdateDiscovery.candidates(
                    bundleIdentifier: entry.bundleIdentifier,
                    currentVersion: entry.updateComparisonVersion.rawValue,
                    catalog: catalog)
                let visible = result.candidates.filter { candidate in
                    guard let skipped = entry.skippedVersion else { return true }
                    return candidate.version.parsedVersion != VersionNumber(skipped)
                }
                if !UpdateDiscovery.latestCandidatesByChannel(visible).isEmpty {
                    total += 1
                }
            }
        }.value
        pendingCount = count
    }
}
