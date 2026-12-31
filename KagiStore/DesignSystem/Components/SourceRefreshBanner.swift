//
//  SourceRefreshBanner.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Persistent partial-failure notice: successful feeds remain available,
/// and users can retry without losing the stale catalog.
struct SourceRefreshBanner: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore

    var body: some View {
        if !sourceStore.lastRefreshErrors.isEmpty {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(Theme.warning)
                    .accessibilityHidden(true)
                Text(
                    "\(sourceStore.lastRefreshErrors.count) source\(sourceStore.lastRefreshErrors.count == 1 ? "" : "s") could not refresh."
                )
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    Task {
                        await sourceStore.refreshAll()
                        libraryStore.checkForUpdates(catalog: sourceStore.catalog)
                    }
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(sourceStore.isRefreshing)
                .accessibilityHint("Refreshes all enabled sources")
            }
            .padding(12)
            .background(Theme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .contain)
        }
    }
}
