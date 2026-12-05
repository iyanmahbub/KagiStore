// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Accent color and color-scheme preferences.
struct AppearanceSettingsSection: View {
    @AppStorage("accentColor") private var accent = "blue"
    @AppStorage("appearanceStyle") private var appearance = "system"

    var body: some View {
        Section("Appearance") {
            Picker("Accent color", selection: $accent) {
                Text("Blue").tag("blue")
                Text("Purple").tag("purple")
                Text("Green").tag("green")
                Text("Orange").tag("orange")
                Text("Red").tag("red")
            }
            Picker("Color scheme", selection: $appearance) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
        }
    }
}
