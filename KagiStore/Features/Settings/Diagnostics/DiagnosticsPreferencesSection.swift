// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Controls metadata-only Spotlight indexing and the bounded in-memory activity ledger.
struct DiagnosticsPreferencesSection: View {
    let container: AppContainer

    @AppStorage("spotlightIndexingEnabled") private var spotlightEnabled = true
    @AppStorage("diagnosticsLogRetention") private var retainedEntryLimit = 200

    var body: some View {
        Section("Spotlight") {
            Toggle("Spotlight indexing", isOn: $spotlightEnabled)
                .onChange(of: spotlightEnabled) { _, _ in
                    Task { await container.indexLibraryForSpotlight() }
                }
            Text("Spotlight stores app names, bundle identifiers, versions, and origin labels only.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .id("diagnostics.spotlight")

        Section("Activity Ledger") {
            Stepper(
                "Retain up to \(retainedEntryLimit) events",
                value: $retainedEntryLimit,
                in: 50...500,
                step: 50
            )
                .onChange(of: retainedEntryLimit) { _, limit in
                    Task { await container.logger.setCapacity(limit) }
                }
            Text("The in-memory ledger stores fixed event names and timestamps, not credentials or file paths.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .id("diagnostics.ledger")
        .task {
            await container.logger.setCapacity(retainedEntryLimit)
        }
    }
}
