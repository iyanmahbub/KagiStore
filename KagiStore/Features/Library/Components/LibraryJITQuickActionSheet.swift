// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Storage
import SwiftUI

/// Requests JIT for one Library app over an already-imported trusted pairing record.
struct LibraryJITQuickActionSheet: View {
    let app: StoredLibraryApp
    let container: AppContainer

    @Environment(\.dismiss) private var dismiss
    @State private var pairingFiles: [URL] = []
    @State private var selectedPairingFileURL: URL?
    @State private var isWorking = false
    @State private var statusMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Target App") {
                    LabeledContent("Name", value: app.name)
                    Text(app.bundleIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Section("Trusted Device") {
                    if pairingFiles.isEmpty {
                        Text("Import a Lockdown pairing record in Games & JIT before requesting JIT.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Pairing record", selection: $selectedPairingFileURL) {
                            Text("Choose a pairing record").tag(nil as URL?)
                            ForEach(pairingFiles, id: \.absoluteString) { fileURL in
                                Text(fileURL.lastPathComponent).tag(Optional(fileURL))
                            }
                        }
                    }
                }
                if let statusMessage {
                    Section("Status") {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(statusMessage == "JIT request completed." ? Color.green : Color.secondary)
                    }
                }
            }
            .navigationTitle("Enable JIT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await enableJIT() }
                    } label: {
                        if isWorking { ProgressView() } else { Text("Enable") }
                    }
                    .disabled(isWorking || selectedPairingFileURL == nil)
                }
            }
            .task { await loadPairingFiles() }
        }
        .presentationDetents([.medium, .large])
    }

    @MainActor
    private func loadPairingFiles() async {
        guard let files = try? await container.pairingFileStore.records() else { return }
        var lockdownFiles: [URL] = []
        for fileURL in files {
            guard let record = try? await container.pairingFileStore.readRecord(from: fileURL),
                  record.format == .lockdown else {
                continue
            }
            lockdownFiles.append(fileURL)
        }
        pairingFiles = lockdownFiles
        selectedPairingFileURL = lockdownFiles.first
    }

    @MainActor
    private func enableJIT() async {
        guard !isWorking, let selectedPairingFileURL else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let record = try await container.pairingFileStore.readRecord(from: selectedPairingFileURL)
            try await container.jitEnabler.enableJIT(bundleIdentifier: app.bundleIdentifier, pairingData: record.data)
            statusMessage = "JIT request completed."
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
