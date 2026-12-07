// Copyright (c) KagiStore. All rights reserved.

import Signing
import SwiftUI

struct RuntimePatchSigningSection: View {
    @Binding var appearanceOverride: AppearanceOverride
    @Binding var enableFilesAccess: Bool
    @Binding var enableLiquidGlassCompatibility: Bool
    @Binding var patchMinimumOS: Bool
    @Binding var minimumOSVersion: String

    var body: some View {
        Section("Runtime & UI Patches") {
            Picker("Appearance", selection: $appearanceOverride) {
                ForEach(AppearanceOverride.allCases, id: \.self) { mode in
                    Text(mode.displayTitle).tag(mode)
                }
            }
            Toggle("Enable Files App Sharing", isOn: $enableFilesAccess)
            Toggle("Liquid Glass Compatibility Mode", isOn: $enableLiquidGlassCompatibility)
            Toggle("Lower Minimum iOS Version", isOn: $patchMinimumOS)
            if patchMinimumOS {
                TextField("MinimumOSVersion (e.g. 15.0)", text: $minimumOSVersion)
                    .keyboardType(.decimalPad)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !Self.isValidMinimumOS(minimumOSVersion) {
                    Label("Use a dotted numeric version such as 15 or 16.4", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    static func isValidMinimumOS(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }
}
