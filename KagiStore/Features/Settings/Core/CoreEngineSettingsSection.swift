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
        case "certificate": "Uses an imported .p12 certificate and matching provisioning profile."
        case "appleID": "Uses a saved Apple ID team and creates a seven-day development profile."
        default: "Selects a usable saved identity and follows your automatic fallback preference."
        }
    }

    var body: some View {
        Section("Signing Engine") {
            Picker("Preferred engine", selection: $signingEngine) {
                Text("Automatic (recommended)").tag("automatic")
                Text("Developer Certificate (.p12)").tag("certificate")
                Text("Free Apple ID (7-day)").tag("appleID")
            }
            .pickerStyle(.menu)
            Text(signingDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Toggle("Switch identity if unavailable", isOn: $autoFallbackEnabled)
            Text("Use another saved signing identity when the preferred option cannot be used.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Section("Tweak Runtime") {
            LabeledContent("Automatic", value: "Detected for each tweak")
            LabeledContent("Modern runtime", value: "ElleKit-compatible injection")
            LabeledContent("Legacy runtime", value: "CydiaSubstrate-compatible injection")
            Text("Runtime requirements are read from each tweak package and preserved during injection.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Section("Install Method") {
            Picker("Preferred route", selection: $transportEngine) {
                Text("Choose Automatically").tag("automatic")
                Text("Local HTTPS installer").tag("offlineLocal")
                Text("External HTTPS manifest").tag("externalManifest")
            }
            .pickerStyle(.menu)
            Text(
                "Use a local server nearby or an HTTPS manifest hosted for the device. "
                    + "Silent Tunnel and App Container stay separate workflows."
            )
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
