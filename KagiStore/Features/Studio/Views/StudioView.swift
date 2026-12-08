// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Entry namespace for the Studio feature: tweak vault, IPA modifier, and inspector flows.
public enum StudioFeature {}
/// Tweak Vault manager with per-tweak toggles and imports for `.deb`, `.dylib`, `.framework`, `.bundle`, and `.appex`.
/// It also includes the IPA Tweak Extractor flow.
struct StudioView: View {
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoredTweak.importedAt, order: .reverse) private var tweaks: [StoredTweak]
    @State private var searchText = ""
    @State private var showingImportPicker = false
    @State private var showingExtractorSheet = false
    @State private var alertMessage: String?

    private var filteredTweaks: [StoredTweak] {
        guard !searchText.isEmpty else { return tweaks }
        return tweaks.filter { tweak in
            tweak.name.localizedCaseInsensitiveContains(searchText)
                || tweak.kindRaw.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        List {
            Section {
                Button {
                    showingExtractorSheet = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "wand.and.rays")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(.tint, in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("IPA Tweak Extractor")
                                .font(.headline)
                            Text("Scan any modded .ipa to save embedded dylibs and frameworks into your Vault.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }

            Section("Tweak Vault (\(filteredTweaks.count))") {
                if filteredTweaks.isEmpty {
                    StatusCardView(
                        title: "No tweaks in Vault",
                        detail: "Import .deb, .dylib, .framework, .bundle, or .appex tweaks, "
                            + "or extract them from an .ipa."
                    )
                } else {
                    ForEach(filteredTweaks) { tweak in
                        TweakVaultRow(tweak: tweak, container: container)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    deleteTweak(tweak)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                }
            }
        }
        .navigationTitle("Tweaks")
        .searchable(text: $searchText, prompt: "Filter tweaks by name or type")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showingImportPicker = true
                    } label: {
                        Label("Import Tweak (.deb / .dylib / .framework)", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        showingExtractorSheet = true
                    } label: {
                        Label("Extract Tweaks from IPA", systemImage: "wand.and.rays")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add or extract tweaks")
            }
        }
        .fileImporter(
            isPresented: $showingImportPicker,
            allowedContentTypes: [.item, .data],
            allowsMultipleSelection: true
        ) { result in
            importTweaks(result)
        }
        .sheet(isPresented: $showingExtractorSheet) {
            IPATweakExtractorSheet(container: container)
        }
        .alert("Tweaks", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    @MainActor
    private func importTweaks(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result else { return }
        var importedCount = 0
        for url in urls {
            do {
                let item = try container.tweakService.importTweak(
                    from: url,
                    intoVaultDirectory: container.tweakVaultDirectory
                )
                let report = try? container.tweakService.inspectDependencies(for: item)
                let attrs = try? FileManager.default.attributesOfItem(atPath: item.fileURL.path)
                let byteSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                let stored = StoredTweak(
                    id: item.id,
                    name: item.name,
                    fileURL: item.fileURL,
                    isEnabled: true,
                    kindRaw: item.fileURL.pathExtension.lowercased(),
                    sizeBytes: byteSize,
                    architectures: report?.architectures ?? [],
                    dependencies: report?.linkedLibraries ?? [],
                    requiresSubstrateLoader: report?.requiresSubstrateLoader ?? false
                )
                modelContext.insert(stored)
                importedCount += 1
            } catch {
                alertMessage = error.localizedDescription
            }
        }
        if importedCount > 0 {
            try? modelContext.save()
        }
    }

    @MainActor
    private func deleteTweak(_ tweak: StoredTweak) {
        try? FileManager.default.removeItem(at: tweak.fileURL)
        modelContext.delete(tweak)
        try? modelContext.save()
    }
}
