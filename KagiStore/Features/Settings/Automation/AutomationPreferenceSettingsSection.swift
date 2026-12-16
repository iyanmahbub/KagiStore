// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Direct routes to the installed-app updater and managed download queue.
struct AutomationPreferenceSettingsSection: View {
    let container: AppContainer

    var body: some View {
        Section {
            NavigationLink {
                UpdatesView(container: container)
            } label: {
                Label("Installed App Updates", systemImage: "arrow.triangle.2.circlepath")
            }
            NavigationLink {
                DownloadsView(container: container)
            } label: {
                Label("Download Queue", systemImage: "arrow.down.circle")
            }
        } header: { Text("Update & Download Queues") }
        .id("automation.queues")
    }
}
