// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// The user's launch destination for the four primary navigation tabs.
struct NavigationPreferencesSection: View {
    @AppStorage("defaultLaunchTab") private var launchTab = "home"
    @AppStorage("floatingActionDestination")
    private var floatingActionRawValue = FloatingActionDestination.search.rawValue

    var body: some View {
        Section("Navigation") {
            Picker("Default launch tab", selection: $launchTab) {
                Text("Home").tag("home")
                Text("Discover").tag("discover")
                Text("Library").tag("library")
                Text("Certificates").tag("certificates")
            }
            Picker("Bottom-right action", selection: $floatingActionRawValue) {
                ForEach(FloatingActionDestination.allCases) { destination in
                    Label(destination.title, systemImage: destination.symbol)
                        .tag(destination.rawValue)
                }
            }
            Text(
                "The circular action opens Search, Settings, or Studio. "
                    + "The profile avatar is hidden when Settings is selected."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
