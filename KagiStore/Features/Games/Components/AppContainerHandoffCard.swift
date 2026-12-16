// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI

/// Reusable card for handing an IPA or a JIT launch request to an installed app container
/// (or emulator) instance via its URL scheme.
///
/// Each instance has its own scheme, so the variant picker is part of the card rather than the
/// host screen — any domain with a signed IPA URL can drop this in.
struct AppContainerHandoffCard: View {
    @Binding var variant: AppContainerHost
    @Binding var ipaURLText: String
    /// Bundle identifier used to build the JIT launch URL; empty disables that action.
    let bundleIdentifier: String
    let onSendIPA: () -> Void
    let onOpenJIT: () -> Void

    var body: some View {
        Section {
            Picker("App container", selection: $variant) {
                ForEach(AppContainerHost.allCases) { target in
                    Text(target.rawValue).tag(target)
                }
            }

            TextField("HTTPS IPA URL", text: $ipaURLText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Button("Send IPA to \(variant.rawValue)", action: onSendIPA)
                .disabled(ipaURLText.isEmpty)

            Button("Open JIT in \(variant.rawValue)", action: onOpenJIT)
                .disabled(bundleIdentifier.isEmpty)
        } header: { Text("App Container Handoff") }
    }
}
