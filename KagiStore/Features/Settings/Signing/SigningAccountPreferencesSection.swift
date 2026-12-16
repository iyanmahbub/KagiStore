// Copyright (c) KagiStore. All rights reserved.

import Signing
import Storage
import SwiftData
import SwiftUI

/// Saved signing defaults reflected when a Library signing sheet opens.
struct SigningAccountPreferencesSection: View {
    @Query(sort: \StoredCertificate.importedAt, order: .reverse)
    private var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse)
    private var appleIDAccounts: [StoredAppleIDAccount]
    @AppStorage("defaultCertificateID") private var defaultCertificateID = ""
    @AppStorage("defaultAppleIDAccountID") private var defaultAppleIDAccountID = ""
    @AppStorage("multiAppleIDEnabled") private var multiAppleIDEnabled = true
    @AppStorage("defaultP12Label") private var defaultP12Label = ""
    @AppStorage("defaultSigningTeamID") private var defaultTeamID = ""
    @AppStorage("developerDeviceName") private var developerDeviceName = "iPhone"
    @AppStorage("ppqProtectionEnabled") private var ppqProtection = false
    @AppStorage("defaultEntitlementPreset")
    private var entitlementPreset = SigningEntitlementPreset.profileDefaults.rawValue
    @AppStorage("extensionSigningPolicy") private var extensionPolicy = "keepMatch"
    @AppStorage("certificateRevocationGuardrail")
    private var revocationGuardrail = RevocationGuardrail.warnBeforeSigning.rawValue
    @AppStorage("defaultBundleIDPrefix") private var bundleIDPrefix = ""
    @AppStorage("defaultBundleIDSuffix") private var bundleIDSuffix = ""
    @AppStorage("defaultEnableFilesAccess") private var enableFilesAccess = false
    @AppStorage("defaultLiquidGlassCompatibility") private var liquidGlassCompatibility = false
    @AppStorage("defaultStripWatchApps") private var stripWatchApps = false
    @AppStorage("defaultStripUnusedLocalizations") private var stripUnusedLocalizations = false

    var body: some View {
        Section {
            Toggle("Allow switching between saved Apple IDs", isOn: $multiAppleIDEnabled)
            Picker("Default certificate", selection: $defaultCertificateID) {
                Text("Choose automatically").tag("")
                ForEach(certificates) { certificate in
                    Text(certificate.name).tag(certificate.id.uuidString)
                }
            }
            Picker("Default Apple ID", selection: $defaultAppleIDAccountID) {
                Text("Choose automatically").tag("")
                ForEach(appleIDAccounts) { account in
                    Text(account.appleIDEmail).tag(account.id.uuidString)
                }
            }
            TextField("Default certificate label", text: $defaultP12Label)
            TextField("Preferred team identifier", text: $defaultTeamID)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            TextField("Developer device name", text: $developerDeviceName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
            LabeledContent("Apple weekly App ID cap", value: "10 per team")
        } header: { Text("Accounts & Identity") }
        .id("core.signing-identity")

        Section {
            TextField("Bundle ID prefix", text: $bundleIDPrefix)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Bundle ID suffix", text: $bundleIDSuffix)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Toggle("Enable Files app sharing", isOn: $enableFilesAccess)
            Toggle("Liquid Glass compatibility patch", isOn: $liquidGlassCompatibility)
            Toggle("Strip Watch companion apps", isOn: $stripWatchApps)
            Toggle("Strip unused localizations", isOn: $stripUnusedLocalizations)
            Text("Defaults are copied into each new signing sheet and can be changed before signing.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Default Signing Modifiers") }
        .id("core.signing-default-modifiers")

        Section {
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
            Picker("Revoked-certificate signing policy", selection: $revocationGuardrail) {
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
        } header: { Text("Signing Policies") }
        .onAppear {
            revocationGuardrail = RevocationGuardrail(persistedValue: revocationGuardrail).rawValue
        }
    }
}
