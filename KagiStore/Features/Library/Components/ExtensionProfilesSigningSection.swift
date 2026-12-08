// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage
import SwiftUI

/// Per-extension provisioning profile assignments for certificate signing.
struct ExtensionProfilesSigningSection: View {
    let identifiers: [String]
    let candidates: [StoredCertificate]
    let isLoading: Bool
    let loadError: String?
    @Binding var selectedProfileIDs: [String: UUID]
    @Binding var removeUncoveredExtensions: Bool

    var body: some View {
        Section {
            if isLoading {
                ProgressView("Inspecting embedded extensions…")
            } else if identifiers.isEmpty {
                Text(loadError ?? "This IPA has no app extensions.")
                    .font(.footnote)
                    .foregroundStyle(loadError == nil ? Color.secondary : Color.red)
            } else {
                ForEach(identifiers, id: \.self) { identifier in
                    Picker(identifier, selection: Binding(
                        get: { selectedProfileIDs[identifier] },
                        set: { selectedProfileIDs[identifier] = $0 }
                    )) {
                        Text("Use main profile if it allows this extension")
                            .tag(Optional<UUID>.none)
                        ForEach(candidates) { certificate in
                            Text("\(certificate.name) · \(certificate.teamIdentifier ?? "Unknown team")")
                                .tag(Optional(certificate.id))
                        }
                    }
                    .pickerStyle(.menu)
                }
                Toggle("Remove extensions without a matching profile", isOn: $removeUncoveredExtensions)
                if let loadError {
                    Text(loadError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        } header: {
            Text("App Extension Profiles")
        } footer: {
            Text(
                "Choose a profile per extension when the main profile does not authorize its bundle ID. "
                    + "The selected certificate and team must also be trusted by every assigned profile."
            )
        }
    }
}
