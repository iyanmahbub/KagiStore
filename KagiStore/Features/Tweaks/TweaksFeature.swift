// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure
import Foundation
import SwiftData
import SwiftUI
import TweakEngine
import UniformTypeIdentifiers

/// Entry namespace for the Tweaks feature.
public enum TweaksFeature {}

/// Tweak Vault manager with per-tweak toggles, `.deb`/`.dylib`/`.framework`/`.bundle`/`.appex` import, and IPA Tweak Extractor flow.
struct TweaksView: View {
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
                        detail: "Import .deb, .dylib, .framework, .bundle, or .appex tweaks, or extract them from an .ipa."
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
                let item = try container.tweakService.importTweak(from: url, intoVaultDirectory: container.tweakVaultDirectory)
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

private struct TweakVaultRow: View {
    @Bindable var tweak: StoredTweak
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink {
                TweakDetailView(tweak: tweak, container: container)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tweak.name)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(".\(tweak.kindRaw.uppercased())")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.tint.opacity(0.14), in: Capsule())
                            .foregroundStyle(.tint)
                        if tweak.requiresSubstrateLoader {
                            Text("ElleKit")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.purple.opacity(0.14), in: Capsule())
                                .foregroundStyle(.purple)
                        }
                        if tweak.sizeBytes > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: tweak.sizeBytes, countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { tweak.isEnabled },
                set: { newValue in
                    tweak.isEnabled = newValue
                    try? modelContext.save()
                }
            ))
            .labelsHidden()
        }
    }
}

/// Detailed Mach-O dependency and loader inspector for a single tweak in the Vault.
struct TweakDetailView: View {
    @Bindable var tweak: StoredTweak
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext
    @State private var liveReport: MachODependencyReport?

    var body: some View {
        List {
            Section("Overview") {
                LabeledContent("Name", value: tweak.name)
                LabeledContent("Type", value: ".\(tweak.kindRaw)")
                if tweak.sizeBytes > 0 {
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: tweak.sizeBytes, countStyle: .file))
                }
                Toggle("Enabled by Default", isOn: Binding(
                    get: { tweak.isEnabled },
                    set: { newValue in
                        tweak.isEnabled = newValue
                        try? modelContext.save()
                    }
                ))
            }

            Section("Loader & Architectures") {
                let archs = liveReport?.architectures ?? tweak.architectures
                LabeledContent("Architectures", value: archs.isEmpty ? "Universal / Resource" : archs.joined(separator: ", "))
                let needsLoader = liveReport?.requiresSubstrateLoader ?? tweak.requiresSubstrateLoader
                HStack {
                    Label("ElleKit / CydiaSubstrate", systemImage: "cpu.fill")
                    Spacer()
                    Text(needsLoader ? "Auto-Injected" : "Not Required")
                        .font(.subheadline)
                        .foregroundStyle(needsLoader ? .purple : .secondary)
                }
                if let installName = liveReport?.installName {
                    LabeledContent("Install Name", value: installName)
                        .font(.caption)
                }
            }

            let linked = liveReport?.linkedLibraries ?? tweak.dependencies
            Section("Mach-O LC_LOAD_DYLIB Dependencies (\(linked.count))") {
                if linked.isEmpty {
                    Text("No dynamic library load commands detected.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(linked, id: \.self) { dep in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dep)
                                .font(.caption.monospaced())
                            let rewritten = TweakLibraryService.rewriteJailbreakDylibPath(dep)
                            if rewritten != dep {
                                Text("Rewritten to \(rewritten)")
                                    .font(.caption2)
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }
            }

            if let rpaths = liveReport?.rpaths, !rpaths.isEmpty {
                Section("Runpath Search Paths (LC_RPATH)") {
                    ForEach(rpaths, id: \.self) { rp in
                        Text(rp).font(.caption.monospaced())
                    }
                }
            }
        }
        .navigationTitle(tweak.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let item = TweakItem(id: tweak.id, name: tweak.name, fileURL: tweak.fileURL, isEnabled: tweak.isEnabled)
            if let report = try? container.tweakService.inspectDependencies(for: item) {
                liveReport = report
                tweak.architectures = report.architectures
                tweak.dependencies = report.linkedLibraries
                tweak.requiresSubstrateLoader = report.requiresSubstrateLoader
                try? modelContext.save()
            }
        }
    }
}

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
                    Text("Extracts non-system .dylib and .framework binaries injected into modded IPAs so you can reuse them on clean updates.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }

                if !extractedArtifacts.isEmpty {
                    Section("Discovered Tweaks (\(extractedArtifacts.count))") {
                        ForEach(extractedArtifacts) { artifact in
                            Button {
                                if selectedArtifactIDs.contains(artifact.id) {
                                    selectedArtifactIDs.remove(artifact.id)
                                } else {
                                    selectedArtifactIDs.insert(artifact.id)
                                }
                            } label: {
                                HStack {
                                    Image(systemName: selectedArtifactIDs.contains(artifact.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedArtifactIDs.contains(artifact.id) ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(artifact.name)
                                            .font(.headline)
                                        Text("\(artifact.relativeBundlePath) · \(ByteCountFormatter.string(fromByteCount: artifact.sizeBytes, countStyle: .file))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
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
                allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data, .archive, .data],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                Task { await scanIPA(url) }
            }
        }
    }

    @MainActor
    private func scanIPA(_ url: URL) async {
        isScanning = true
        errorMessage = nil
        cleanupTempVault()
        defer { isScanning = false }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let stageVault = FileManager.default.temporaryDirectory.appendingPathComponent("KagiVaultScan-\(UUID().uuidString)", isDirectory: true)
        scanTempVault = stageVault

        do {
            let localIPA = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).ipa")
            defer { try? FileManager.default.removeItem(at: localIPA) }
            try FileManager.default.copyItem(at: url, to: localIPA)

            let found = try container.ipaTweakExtractor.extractTweaks(
                fromIPA: localIPA,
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
