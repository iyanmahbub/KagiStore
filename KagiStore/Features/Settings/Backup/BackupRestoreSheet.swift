// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

struct BackupRestoreSelection: Sendable {
    var vaultSecrets = true
    var repositories = true
    var signingPresets = true
    var tweakMetadata = true
    var preferences = true
}

struct BackupRestoreSheet: View {
    let contents: VaultBackupDecodedContents
    let onRestore: (BackupRestoreSelection) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection = BackupRestoreSelection()

    private var metadata: SettingsBackupSnapshot? {
        guard let data = contents.additionalEntries["settings.snapshot.v1"] else { return nil }
        return try? JSONDecoder().decode(SettingsBackupSnapshot.self, from: data)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Restore \(contents.secrets.count) Keychain secrets", isOn: $selection.vaultSecrets)
                    Text("Secrets are restored only after you confirm this selection.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: { Text("Secure Vault") }

                if let metadata {
                    Section {
                        if !metadata.repositories.isEmpty {
                            Toggle(
                                "Repository sources (\(metadata.repositories.count))",
                                isOn: $selection.repositories
                            )
                        }
                        if !metadata.signingPresets.isEmpty {
                            Toggle(
                                "Signing presets (\(metadata.signingPresets.count))",
                                isOn: $selection.signingPresets
                            )
                        }
                        if !metadata.tweaks.isEmpty {
                            Toggle(
                                "Tweak metadata (\(metadata.tweaks.count))",
                                isOn: $selection.tweakMetadata
                            )
                            Text("Tweak records are restored only when their files already exist locally.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if !metadata.preferences.isEmpty {
                            Toggle(
                                "App preferences (\(metadata.preferences.count))",
                                isOn: $selection.preferences
                            )
                        }
                    } header: { Text("App Data") }
                } else {
                    ContentUnavailableView(
                        "Vault-only backup",
                        systemImage: "lock.doc",
                        description: Text("This archive contains Keychain data but no selectable app metadata.")
                    )
                }
            }
            .navigationTitle("Choose Restore Data")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Restore Selected") {
                        onRestore(selection)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
