// Copyright (c) KagiStore. All rights reserved.

import Signing
import SwiftUI

/// Saved signing defaults reflected when a Library signing sheet opens.
struct SigningAccountPreferencesSection: View {
    @AppStorage("multiAppleIDEnabled") private var multiAppleIDEnabled = true
    @AppStorage("defaultP12Label") private var defaultP12Label = ""
    @AppStorage("defaultSigningTeamID") private var defaultTeamID = ""
    @AppStorage("developerDeviceName") private var developerDeviceName = "iPhone"
    @AppStorage("ppqProtectionEnabled") private var ppqProtection = false
    @AppStorage("defaultEntitlementPreset")
    private var entitlementPreset = SigningEntitlementPreset.profileDefaults.rawValue
    @AppStorage("extensionSigningPolicy") private var extensionPolicy = "keepMatch"
    @AppStorage("certificateRevocationGuardrail")
    private var revocationGuardrail = RevocationGuardrail.blockSigning.rawValue

    var body: some View {
        Section("Accounts & Identity") {
            Toggle("Allow switching between saved Apple IDs", isOn: $multiAppleIDEnabled)
            TextField("Default certificate label", text: $defaultP12Label)
            TextField("Preferred team identifier", text: $defaultTeamID)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            TextField("Developer device name", text: $developerDeviceName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
            LabeledContent("Apple weekly App ID cap", value: "10 per team")
        }
        .id("core.signing-identity")

        Section("Signing Policies") {
            Toggle("Enable PPQ protection by default", isOn: $ppqProtection)
            Picker("Entitlements preset", selection: $entitlementPreset) {
                ForEach(SigningEntitlementPreset.allCases) { preset in
                    Text(preset.title).tag(preset.rawValue)
                }
            }
            Picker("Extension policy", selection: $extensionPolicy) {
                Text("Keep & Match Profiles").tag("keepMatch")
                Text("Remove Uncovered Extensions").tag("removeUncovered")
            }
            Picker("Revocation guardrail", selection: $revocationGuardrail) {
                ForEach(RevocationGuardrail.allCases) { policy in
                    Text(policy.title).tag(policy.rawValue)
                }
            }
            Text(RevocationGuardrail(persistedValue: revocationGuardrail).explanation)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Presets only copy entitlements authorized by the selected provisioning profile.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
