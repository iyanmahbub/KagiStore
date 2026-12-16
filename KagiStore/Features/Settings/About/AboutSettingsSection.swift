// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Legacy inline route to the isolated About destination.
struct AboutSettingsSection: View {
    let container: AppContainer

    var body: some View {
        Section {
            NavigationLink {
                AboutScreen(container: container)
            } label: {
                Label("About KagiStore", systemImage: "info.circle")
            }
        } header: { Text("About") }
        .id("about.details")
    }
}
