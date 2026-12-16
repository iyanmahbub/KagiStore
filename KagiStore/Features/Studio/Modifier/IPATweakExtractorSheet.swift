// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Interactive sheet that scans an imported `.ipa` archive and imports selected embedded tweaks into the Tweak Vault.
struct IPATweakExtractorSheet: View {
    let container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var includeBundlesAndExtensions = false
    @State private var showingIPAPicker = false
    @State private var isScanning = false
    @State private var extractedArtifacts: [ExtractedTweakArtifact] = []
    @State private var selectedArtifactIDs: Set<UUID> = []
    @State private var scanTempVault: URL?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Include .bundle & .appex Plugins", isOn: $includeBundlesAndExtensions)
                    Button {
                        showingIPAPicker = true
                    } label: {
                        HStack {
                            Label("Select Modded .ipa File", systemImage: "doc.zipper")
                            Spacer()
                            if isScanning { ProgressView() }
                        }
                    }
                    .disabled(isScanning)
                } footer: {
                    Text(
                        "Extracts non-system .dylib and .framework binaries injected into modded IPAs "
                            + "so you can reuse them on clean updates."
                    )
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }

                if !extractedArtifacts.isEmpty {
                    Section {
                        ForEach(extractedArtifacts) { artifact in
                            Button {
                                if selectedArtifactIDs.contains(artifact.id) {
                                    selectedArtifactIDs.remove(artifact.id)
                                } else {
                                    selectedArtifactIDs.insert(artifact.id)
                                }
                            } label: {
                                HStack {
                                    Image(
                                        systemName: selectedArtifactIDs.contains(artifact.id)
                                            ? "checkmark.circle.fill"
                                            : "circle"
                                    )
                                        .foregroundStyle(
                                            selectedArtifactIDs.contains(artifact.id)
                                                ? Color.accentColor
                                                : Color.secondary
                                        )
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(artifact.name)
                                            .font(.headline)
                                        let size = ByteCountFormatter.string(
                                            fromByteCount: artifact.sizeBytes,
                                            countStyle: .file
                                        )
                                        Text("\(artifact.relativeBundlePath) · \(size)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    } header: { Text("Discovered Tweaks (\(extractedArtifacts.count))") }
                }
            }
            .navigationTitle("Extract Tweaks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        cleanupTempVault()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save (\(selectedArtifactIDs.count))") {
                        saveSelectedArtifacts()
                    }
                    .disabled(selectedArtifactIDs.isEmpty)
                }
            }
            .fileImporter(
                isPresented: $showingIPAPicker,
                allowedContentTypes: [
                    UTType(filenameExtension: "ipa") ?? .data,
                    UTType(filenameExtension: "tipa") ?? .data,
                    .item,
                    .archive,
                    .zip,
                    .data
                ],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                do {
                    let staged = try SecurityScopedFileCopier.copy(
                        from: url,
                        to: try SecurityScopedFileCopier.applicationSupportDirectory()
                    )
                    Task { await scanIPA(staged) }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    @MainActor
    private func scanIPA(_ url: URL) async {
        isScanning = true
        errorMessage = nil
        cleanupTempVault()
        defer { isScanning = false }

        let stageVault = FileManager.default.temporaryDirectory.appendingPathComponent(
            "KagiVaultScan-\(UUID().uuidString)",
            isDirectory: true
        )
        scanTempVault = stageVault

        do {
            defer { try? FileManager.default.removeItem(at: url) }
            let found = try container.ipaTweakExtractor.extractTweaks(
                fromIPA: url,
                intoVaultDirectory: stageVault,
                includeBundlesAndExtensions: includeBundlesAndExtensions
            )
            extractedArtifacts = found
            selectedArtifactIDs = Set(found.map(\.id))
            if found.isEmpty {
                errorMessage = "No embedded third-party dylibs or frameworks were found in this IPA."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func saveSelectedArtifacts() {
        let fm = FileManager.default
        let chosen = extractedArtifacts.filter { selectedArtifactIDs.contains($0.id) }
        for item in chosen {
            do {
                let imported = try container.tweakService.importTweak(
                    from: item.stagedURL,
                    intoVaultDirectory: container.tweakVaultDirectory
                )
                let report = try? container.tweakService.inspectDependencies(for: imported)
                let stored = StoredTweak(
                    name: imported.name,
                    fileURL: imported.fileURL,
                    isEnabled: true,
                    kindRaw: item.kind.rawValue,
                    sizeBytes: item.sizeBytes,
                    architectures: report?.architectures ?? [],
                    dependencies: report?.linkedLibraries ?? item.dependencies,
                    requiresSubstrateLoader: report?.requiresSubstrateLoader ?? false
                )
                modelContext.insert(stored)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        _ = fm
        try? modelContext.save()
        cleanupTempVault()
        dismiss()
    }

    private func cleanupTempVault() {
        if let scanTempVault {
            try? FileManager.default.removeItem(at: scanTempVault)
            self.scanTempVault = nil
        }
    }
}
