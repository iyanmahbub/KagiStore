// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Defaults consumed by certificate and Free Apple ID signing workflows.
struct CoreEngineSettingsSection: View {
    @AppStorage("preferredSigningEngine") private var signingEngine = "automatic"
    @AppStorage("preferredTransportEngine") private var transportEngine = "automatic"
    @AppStorage("anisetteServerMode") private var anisetteMode = "default"
    @AppStorage("anisetteCustomServerURL") private var customAnisetteURL = ""

    var body: some View {
        Section("Signing Engine") {
            Picker("Preferred engine", selection: $signingEngine) {
                Text("Auto").tag("automatic")
                Text("Certificate (Zsign)").tag("certificate")
                Text("Apple ID (Anisette v3)").tag("appleID")
            }
            .pickerStyle(.menu)
            Text("Auto selects an available signing identity and falls back to a connected Apple ID when needed.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Section("Transport Engine") {
            Picker("Preferred route", selection: $transportEngine) {
                Text("Automatic (Local HTTPS)").tag("automatic")
                Text("External Manifest").tag("externalManifest")
            }
            .pickerStyle(.segmented)
            Text("Use a hosted HTTPS manifest when local device entitlements or trust are unavailable.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Section("Anisette v3") {
            Picker("Server", selection: $anisetteMode) {
                Text("Default").tag("default")
                Text("Custom").tag("custom")
                Text("Self-hosted").tag("selfHosted")
            }
            .pickerStyle(.segmented)
            if anisetteMode != "default" {
                TextField("HTTPS Anisette server URL", text: $customAnisetteURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Text("Custom URLs are used for the next Apple ID sign-in. HTTPS and a valid host are required.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
