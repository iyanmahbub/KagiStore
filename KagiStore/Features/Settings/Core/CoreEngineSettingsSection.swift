// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Plain-language defaults for the app's supported signing and installation paths.
struct CoreEngineSettingsSection: View {
    @AppStorage("preferredSigningEngine") private var signingEngine = "automatic"
    @AppStorage("preferredTransportEngine") private var transportEngine = "automatic"
    @AppStorage("autoFallbackEnabled") private var autoFallbackEnabled = true
    @AppStorage("anisetteServerMode") private var anisetteMode = "default"
    @AppStorage("anisetteCustomServerURL") private var customAnisetteURL = ""

    private var signingDescription: String {
        switch signingEngine {
        case "certificate": "Uses an imported .p12 certificate and its provisioning profile."
        case "appleID": "Uses a saved Apple ID team with the local signing pipeline."
        default: "Chooses a usable signing identity from your saved accounts."
        }
    }

    var body: some View {
        Section("Signing Engine") {
            Picker("Preferred engine", selection: $signingEngine) {
                Text("Auto").tag("automatic")
                Text("Standard").tag("certificate")
                Text("Fast Native").tag("appleID")
            }
            .pickerStyle(.menu)
            Text(signingDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Toggle("Auto-Fallback", isOn: $autoFallbackEnabled)
            Text("Use another saved identity when the preferred signing source is unavailable.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Section("Tweak Runtime") {
            LabeledContent("Auto", value: "Detected per tweak")
            LabeledContent("Modern", value: "ElleKit compatibility")
            LabeledContent("Classic", value: "Substrate compatibility")
            Text("Runtime requirements are read from each tweak package and preserved during injection.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Section("Install Method") {
            Picker("Preferred route", selection: $transportEngine) {
                Text("Auto").tag("automatic")
                Text("Offline Local").tag("offlineLocal")
                Text("Direct OTA").tag("externalManifest")
            }
            .pickerStyle(.menu)
            Text("Silent Tunnel and App Container remain available as separate device workflows.")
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
