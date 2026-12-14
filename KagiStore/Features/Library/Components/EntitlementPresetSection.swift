// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import Storage
import SwiftUI

/// Profile-backed entitlement presets plus an advanced editable XML field.
struct EntitlementPresetSection: View {
    let method: SigningMethod
    let certificateID: UUID?
    let selectedAppGroups: Set<String>
    let vault: KeychainVault

    @Binding var preset: SigningEntitlementPreset
    @Binding var customXML: String
    @Binding var errorMessage: String?
    @State private var availablePresets: [SigningEntitlementPreset] = [.profileDefaults, .custom]

    var body: some View {
        Section {
            Picker("Preset", selection: $preset) {
                ForEach(availablePresets) { option in
                    Text(option.title).tag(option)
                }
            }
            .disabled(method != .certificate)

            TextEditor(text: $customXML)
                .font(.caption.monospaced())
                .frame(minHeight: 100)
        } header: {
            Text("Entitlement Preset & Custom XML")
        } footer: {
            Text("Presets copy only values authorized by the selected profile. Signing validates every value again.")
        }
        .onAppear { Task { await refreshAvailablePresets() } }
        .onChange(of: certificateID) { _, _ in Task { await refreshAvailablePresets() } }
        .onChange(of: selectedAppGroups) { _, _ in Task { await refreshAvailablePresets() } }
        .onChange(of: method) { _, _ in Task { await refreshAvailablePresets() } }
        .onChange(of: preset) { _, selected in
            Task { await apply(selected) }
        }
    }

    @MainActor
    private func refreshAvailablePresets() async {
        let profileData: Data?
        if method == .certificate, let certificateID {
            profileData = try? await vault.data(for: CertificateVaultKeys.provision(certificateID))
        } else {
            profileData = nil
        }
        availablePresets = SigningEntitlementPreset.available(
            profileData: profileData,
            selectedAppGroups: selectedAppGroups.sorted()
        )
        if !availablePresets.contains(preset) { preset = .profileDefaults }
    }

    @MainActor
    private func apply(_ selected: SigningEntitlementPreset) async {
        guard selected != .custom else { return }
        guard selected != .profileDefaults else {
            customXML = ""
            errorMessage = nil
            return
        }
        guard method == .certificate,
              let certificateID,
              let profileData = try? await vault.data(for: CertificateVaultKeys.provision(certificateID)) else {
            errorMessage = "Choose a certificate with a readable provisioning profile to apply this preset."
            return
        }
        do {
            customXML = try selected.makeXML(
                profileData: profileData,
                selectedAppGroups: selectedAppGroups.sorted()
            ) ?? ""
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
