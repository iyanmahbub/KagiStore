// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage
import SwiftUI

/// Per-extension provisioning assignments and explicit keep-or-strip choices.
struct ExtensionProfilesSigningSection: View {
    let identifiers: [String]
    let candidates: [StoredCertificate]
    let isLoading: Bool
    let loadError: String?
    let allowsProfileAssignment: Bool
    @Binding var selectedProfileIDs: [String: UUID]
    @Binding var strippedExtensionIdentifiers: Set<String>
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
                    extensionRow(identifier)
                }
                Toggle(
                    "Automatically remove kept extensions without a matching profile",
                    isOn: $removeUncoveredExtensions
                )
                if let loadError {
                    Text(loadError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        } header: {
            Text("App Extension Profiles")
        } footer: {
            if allowsProfileAssignment {
                Text(
                    "Choose which extensions to keep. Assign a profile when the main profile does not authorize "
                        + "its bundle ID; the certificate and team must be trusted by every assigned profile."
                )
            } else {
                Text(
                    "Keep extensions only when the Apple ID main profile authorizes them. Unresolved extensions "
                        + "block signing unless you explicitly select removal above or strip each extension."
                )
            }
        }
    }

    private func extensionRow(_ identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle(isOn: keepBinding(for: identifier)) {
                Text(identifier)
                    .font(.caption.monospaced())
                    .lineLimit(2)
            }
            if strippedExtensionIdentifiers.contains(identifier) {
                Label("Will be removed before signing", systemImage: "trash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if allowsProfileAssignment {
                Picker("Provisioning profile", selection: profileBinding(for: identifier)) {
                    Text("Use main profile if authorized")
                        .tag(Optional<UUID>.none)
                    ForEach(candidates) { certificate in
                        Text("\(certificate.name) · \(certificate.teamIdentifier ?? "Unknown team")")
                            .tag(Optional(certificate.id))
                    }
                }
                .pickerStyle(.menu)
            } else {
                Text(
                    "Apple ID signing uses the main profile only; unresolved extensions must be kept "
                        + "and signing will stop, or you can explicitly remove them above."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private func keepBinding(for identifier: String) -> Binding<Bool> {
        Binding(
            get: { !strippedExtensionIdentifiers.contains(identifier) },
            set: { shouldKeep in
                if shouldKeep {
                    strippedExtensionIdentifiers.remove(identifier)
                } else {
                    strippedExtensionIdentifiers.insert(identifier)
                }
            }
        )
    }

    private func profileBinding(for identifier: String) -> Binding<UUID?> {
        Binding(
            get: { selectedProfileIDs[identifier] },
            set: { selectedProfileIDs[identifier] = $0 }
        )
    }
}
