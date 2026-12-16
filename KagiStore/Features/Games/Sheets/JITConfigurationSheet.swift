// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI

/// Configuration sheet for requesting JIT over the pairing tunnel.
///
/// Collects the two inputs the debugger handshake needs — which pairing record authorizes the
/// tunnel, and which app should be granted JIT — then hands the request back to the caller.
/// Presented from the Games console but independent of it, so the same sheet can serve an
/// emulator launcher or any future JIT entry point.
struct JITConfigurationSheet: View {
    let pairingFiles: [URL]
    @Binding var selectedPairingFileURL: URL?
    @Binding var bundleIdentifier: String
    /// True while a request is already in flight; disables submission.
    let isWorking: Bool
    let onSubmit: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var canSubmit: Bool {
        !isWorking && !bundleIdentifier.isEmpty && selectedPairingFileURL != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if pairingFiles.isEmpty {
                        Text("Import a pairing file in the Games console first.")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Pairing record", selection: $selectedPairingFileURL) {
                            Text("Choose a pairing record").tag(nil as URL?)
                            ForEach(pairingFiles, id: \.self) { fileURL in
                                Text(fileURL.lastPathComponent).tag(Optional(fileURL))
                            }
                        }
                    }
                } header: { Text("Pairing Record") }

                Section {
                    TextField("App bundle identifier", text: $bundleIdentifier)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Attaches debugserver over the authorized device tunnel to grant the selected app JIT.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: { Text("Target App") }
            }
            .navigationTitle("Enable JIT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enable") {
                        onSubmit()
                        dismiss()
                    }
                    .disabled(!canSubmit)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
