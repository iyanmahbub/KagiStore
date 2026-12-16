// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// App identity, clone, PPQ, and archive-slimming controls for the signing sheet.
struct SigningOptionsSection: View {
    @Binding var displayName: String
    @Binding var bundleIdentifier: String
    @Binding var version: String
    @Binding var enablesCloning: Bool
    @Binding var cloneSuffix: String
    @Binding var enablesPPQ: Bool
    @Binding var stripsWatchApps: Bool
    @Binding var stripsLocalizations: Bool

    var body: some View {
        Section {
            TextField("Display Name", text: $displayName)
            TextField("Bundle Identifier", text: $bundleIdentifier)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Version", text: $version)
                .textInputAutocapitalization(.never)
        } header: { Text("App Identity") }

        Section {
            Toggle("App Cloner (Side-by-Side Install)", isOn: $enablesCloning)
            if enablesCloning {
                TextField("Clone Suffix (e.g. work, 2)", text: $cloneSuffix)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Toggle("PPQ Anti-Revoke Bundle Protection", isOn: $enablesPPQ)
            Toggle("Strip Embedded Watch/ Companion Apps", isOn: $stripsWatchApps)
            Toggle("Strip Unused .lproj Localizations", isOn: $stripsLocalizations)
        } header: { Text("App Cloner, PPQ & IPA Slimmer") }
    }
}
