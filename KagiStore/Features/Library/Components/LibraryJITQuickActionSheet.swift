// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI
import UniformTypeIdentifiers

/// Requests JIT for one Library app over an already-imported trusted pairing record.
struct LibraryJITQuickActionSheet: View {
    let app: StoredLibraryApp
    let container: AppContainer

    @Environment(\.dismiss) private var dismiss
    @State private var pairingFiles: [URL] = []
    @State private var selectedPairingFileURL: URL?
    @State private var jitScripts: [JITScriptRecord] = []
    @State private var selectedScriptID: String?
    @State private var showingScriptImporter = false
    @State private var isWorking = false
    @State private var statusMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Name", value: app.name)
                    Text(app.bundleIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } header: { Text("Target App") }
                Section {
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
                } header: { Text("Trusted Device") }
                Section {
                    Picker("Assigned script", selection: $selectedScriptID) {
                        Text("None").tag(nil as String?)
                        ForEach(jitScripts) { script in
                            Text("\(script.fileName) · \(String(script.sha256.prefix(8)))")
                                .tag(Optional(script.id))
                        }
                    }
                    Button("Import JavaScript file", systemImage: "doc.badge.plus") {
                        showingScriptImporter = true
                    }
                    Text("The selected script is verified by SHA-256 and included in the launch handoff.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: { Text("JIT Script") }
                if let statusMessage {
                    Section {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(statusMessage == "JIT request completed." ? Color.green : Color.secondary)
                    } header: { Text("Status") }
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
            .task {
                await loadPairingFiles()
                await loadJITScripts()
            }
            .onChange(of: selectedScriptID) { _, id in
                Task { await assignScript(id) }
            }
            .fileImporter(
                isPresented: $showingScriptImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false,
                onCompletion: importJITScript
            )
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
    private func loadJITScripts() async {
        do {
            let store = try container.makeJITScriptStore()
            jitScripts = await store.allScripts()
            selectedScriptID = try await store.assignedScript(for: app.bundleIdentifier)?.record.id
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func assignScript(_ id: String?) async {
        do {
            try await container.makeJITScriptStore().assign(scriptID: id, to: app.bundleIdentifier)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func importJITScript(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        guard url.pathExtension.lowercased() == "js" else {
            statusMessage = "Choose a .js JavaScript file."
            return
        }
        Task {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let store = try container.makeJITScriptStore()
                let record = try await store.importScript(data: data, fileName: url.lastPathComponent)
                jitScripts = await store.allScripts()
                selectedScriptID = record.id
                statusMessage = "Imported and assigned \(record.fileName)."
            } catch {
                statusMessage = error.localizedDescription
            }
        }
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
