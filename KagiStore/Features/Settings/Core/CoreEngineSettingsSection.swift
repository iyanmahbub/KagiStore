// Copyright (c) KagiStore. All rights reserved.

import Signing
import SwiftUI

/// Plain-language defaults for the app's supported signing and installation paths.
struct CoreEngineSettingsSection: View {
    @AppStorage("preferredSigningEngine") private var signingEngine = "automatic"
    @AppStorage("preferredTransportEngine") private var transportEngine = "automatic"
    @AppStorage("autoFallbackEnabled") private var autoFallbackEnabled = true
    @AppStorage("anisetteServerMode") private var anisetteMode = "default"
    @AppStorage("anisetteCustomServerURL") private var customAnisetteURL = ""

    private var signingDescription: String {
        switch SigningEngineMode(persistedValue: signingEngine) {
        case .standard: "Standard signs with an imported .p12 certificate and matching profile."
        case .native: "Native handles Free Apple ID authentication and development-profile provisioning."
        case .core:
            "Core is the in-house signing boundary. Until its IPA backend is active, "
                + "fallback uses Native then Standard."
        case .automatic:
            "Auto prefers Core when active, then Native for Free Apple ID provisioning, then Standard."
        }
    }

    var body: some View {
        Section("Signing Engine") {
            Picker("Preferred engine", selection: $signingEngine) {
                Text("Auto").tag(SigningEngineMode.automatic.rawValue)
                Text("Core").tag(SigningEngineMode.core.rawValue)
                Text("Native").tag(SigningEngineMode.native.rawValue)
                Text("Standard").tag(SigningEngineMode.standard.rawValue)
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
        .onAppear {
            let migratedMode = SigningEngineMode(persistedValue: signingEngine)
            if signingEngine != migratedMode.rawValue {
                signingEngine = migratedMode.rawValue
            }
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
                Text("Custom Server").tag("custom")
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
