// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// The user's launch destination for the four primary navigation tabs.
struct NavigationPreferencesSection: View {
    @AppStorage("defaultLaunchTab") private var launchTab = "home"

    var body: some View {
        Section("Navigation") {
            Picker("Default launch tab", selection: $launchTab) {
                Text("Home").tag("home")
                Text("Discover").tag("discover")
                Text("Library").tag("library")
                Text("Certificates").tag("certificates")
            }
            Text("Search is always available from the floating button and remains separate from the tab capsule.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
