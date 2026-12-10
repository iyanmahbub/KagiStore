// Copyright (c) KagiStore. All rights reserved.

import Signing
import SwiftUI

/// Plain-language defaults for the app's supported signing and installation paths.
struct CoreEngineSettingsSection: View {
    @AppStorage("preferredSigningEngine") private var signingEngine = "automatic"
    @AppStorage("autoFallbackEnabled") private var autoFallbackEnabled = true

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
        .id("core.signing-engine")
        .onAppear {
            let normalizedEngine = SigningEngineMode(persistedValue: signingEngine)
            if signingEngine != normalizedEngine.rawValue {
                signingEngine = normalizedEngine.rawValue
            }
        }

        Section("Tweak Runtime") {
            LabeledContent("Runtime selection", value: "Automatic")
            LabeledContent("Modern runtime", value: "ElleKit-compatible injection")
            LabeledContent("Legacy runtime", value: "CydiaSubstrate-compatible injection")
            Text("Runtime requirements are read from each tweak package and preserved during injection.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .id("core.tweak-runtime")
    }
}
