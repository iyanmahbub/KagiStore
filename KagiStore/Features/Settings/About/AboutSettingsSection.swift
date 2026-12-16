// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Legacy inline route to the isolated About destination.
struct AboutSettingsSection: View {
    let container: AppContainer

    var body: some View {
        Section("About") {
            NavigationLink {
                AboutScreen(container: container)
            } label: {
                Label("About KagiStore", systemImage: "info.circle")
            }
        }
        .id("about.details")
    }
}
