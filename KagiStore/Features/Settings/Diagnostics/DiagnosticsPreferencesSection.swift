// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Opt-ins for the system surfaces that expose local app metadata.
struct DiagnosticsPreferencesSection: View {
    let container: AppContainer

    @AppStorage("liveActivitiesEnabled") private var liveActivitiesEnabled = true
    @AppStorage("spotlightIndexingEnabled") private var spotlightEnabled = true

    var body: some View {
        Section("On-Device Services") {
            Toggle("Download Live Activities", isOn: $liveActivitiesEnabled)
                .onChange(of: liveActivitiesEnabled) { _, enabled in
                    container.downloads.setLiveActivitiesEnabled(enabled)
                }
            Toggle("Spotlight indexing", isOn: $spotlightEnabled)
                .onChange(of: spotlightEnabled) { _, _ in
                    Task { await container.indexLibraryForSpotlight() }
                }
            Text("Spotlight stores app names, bundle identifiers, versions, and origin labels only.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
