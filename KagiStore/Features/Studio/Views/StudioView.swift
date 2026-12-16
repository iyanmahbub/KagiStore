// Copyright (c) KagiStore. All rights reserved.
// This feature's single view composes tweak management, extraction, and local container workflows.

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
struct StudioView: View { // swiftlint:disable:this type_body_length
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoredTweak.importedAt, order: .reverse) private var tweaks: [StoredTweak]
    @State private var searchText = ""
    @State private var showingImportPicker = false
    @State private var showingExtractorSheet = false
    @State private var alertMessage: String?
    @State private var isIndexingTransferredTweaks = false

    private var filteredTweaks: [StoredTweak] {
        guard !searchText.isEmpty else { return tweaks }
        return tweaks.filter { tweak in
            tweak.name.localizedCaseInsensitiveContains(searchText)
                || tweak.kindRaw.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        List {
            quickWorkbenchSection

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

            Section {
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
            } header: { Text("Tweak Vault (\(filteredTweaks.count))") }

            moreToolsSection
        }
        .scrollContentBackground(.hidden)
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
        .navigationTitle("Studio")
        .searchable(text: $searchText, prompt: "Filter tweaks by name or type")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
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
        .onAppear(perform: indexTransferredTweaks)
        .fileImporter(
            isPresented: $showingImportPicker,
            allowedContentTypes: [.item, .archive, .zip, .data],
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

    private var quickWorkbenchSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                workbenchTile(title: "IPA Explorer", detail: "Inspect archive metadata", symbol: "doc.zipper") {
                    IPAStudioView()
                }
                Button {
                    showingImportPicker = true
                } label: {
                    workbenchCard(title: "Tweak Vault", detail: "Import and manage tweaks", symbol: "puzzlepiece.extension")
                }
                .buttonStyle(.plain)
                Button {
                    container.tabs.requestLibraryImport()
                } label: {
                    workbenchCard(title: "Import IPA", detail: "Add an app to your Library", symbol: "square.and.arrow.down")
                }
                .buttonStyle(.plain)
                workbenchTile(title: "App Library", detail: "Sign, install, or clone apps", symbol: "square.stack.3d.up") {
                    LibraryView(container: container)
                }
            }
            .padding(.vertical, 6)
        } header: { Text("Workbench") }
    }

    private var moreToolsSection: some View {
        Section {
            NavigationLink {
                BinaryInspectorView(container: container)
            } label: {
                workflowLabel(title: "Binary Inspector", detail: "FairPlay, archive integrity, and Mach-O links", symbol: "cpu")
            }
            NavigationLink {
                GamesView(container: container)
            } label: {
                workflowLabel(title: "Pairing & JIT", detail: "Device sessions and app-container handoff", symbol: "bolt.horizontal.circle")
            }
            NavigationLink {
                URLSchemeTesterView()
            } label: {
                workflowLabel(title: "URL Scheme Lab", detail: "Test a trusted link or installed app scheme", symbol: "arrow.up.right.square")
            }
            NavigationLink {
                GPXLocationSimulatorView(container: container)
            } label: {
                workflowLabel(title: "Route Simulator", detail: "Preview GPX routes and location playback", symbol: "point.topleft.down.curvedto.point.bottomright.up")
            }
            NavigationLink {
                FilesView(container: container)
            } label: {
                workflowLabel(title: "Transfer Workspace", detail: "Wi-Fi, WebDAV, and local file exchange", symbol: "wifi.router")
            }
            NavigationLink {
                VirtualContainerListView(container: container)
            } label: {
                workflowLabel(title: "Virtual Containers", detail: "Profiles, launch mode, and isolated app data", symbol: "shippingbox")
            }
            Button {
                container.tabs.settingsPresented = true
            } label: {
                workflowLabel(title: "Diagnostics & Logs", detail: "Redacted reports and runtime logs", symbol: "stethoscope")
            }
        } header: { Text("More Tools") }
    }

    private func workbenchTile<Destination: View>(
        title: String,
        detail: String,
        symbol: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination()) {
            workbenchCard(title: title, detail: detail, symbol: symbol)
        }
        .buttonStyle(.plain)
    }

    private func workbenchCard(title: String, detail: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .padding(12)
        .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
    }

    private func workflowLabel(title: String, detail: String, symbol: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
        }
        .padding(.vertical, 3)
    }

    @MainActor
    private func importTweaks(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result else { return }
        var importedCount = 0
        for url in urls {
            do {
                let staged = try SecurityScopedFileCopier.copy(
                    from: url,
                    to: try SecurityScopedFileCopier.applicationSupportDirectory()
                )
                defer { try? FileManager.default.removeItem(at: staged) }
                let item = try container.tweakService.importTweak(
                    from: staged,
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
    // swiftlint:disable:next function_body_length
    private func indexTransferredTweaks() {
        guard !isIndexingTransferredTweaks else { return }
        isIndexingTransferredTweaks = true
        Task {
            defer { isIndexingTransferredTweaks = false }
            let fileManager = FileManager.default
            let knownPaths = Set(tweaks.map { $0.fileURL.standardizedFileURL.path })
            let supportedKinds: Set<String> = ["deb", "dylib", "framework", "bundle", "appex"]
            let urls = (try? fileManager.contentsOfDirectory(
                at: container.tweakVaultDirectory,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                    .fileSizeKey
                ],
                options: [.skipsHiddenFiles]
            )) ?? []
            let service = container.tweakService
            var insertedCount = 0

            for url in urls {
                let fileURL = url.standardizedFileURL
                let fileExtension = url.pathExtension.lowercased()
                guard supportedKinds.contains(fileExtension),
                      !knownPaths.contains(fileURL.path),
                      let values = try? url.resourceValues(forKeys: [
                          .isDirectoryKey,
                          .isRegularFileKey,
                          .isSymbolicLinkKey,
                          .fileSizeKey
                      ]),
                      values.isSymbolicLink != true else {
                    continue
                }
                let isBundle = ["framework", "bundle", "appex"].contains(fileExtension)
                guard isBundle ? values.isDirectory == true : values.isRegularFile == true else { continue }

                let item = TweakItem(
                    name: url.deletingPathExtension().lastPathComponent,
                    fileURL: fileURL,
                    isEnabled: true
                )
                let report = try? await Task.detached(priority: .utility) {
                    try service.inspectDependencies(for: item)
                }.value
                let stored = StoredTweak(
                    id: item.id,
                    name: item.name,
                    fileURL: fileURL,
                    isEnabled: true,
                    kindRaw: fileExtension,
                    sizeBytes: Int64(values.fileSize ?? 0),
                    architectures: report?.architectures ?? [],
                    dependencies: report?.linkedLibraries ?? [],
                    requiresSubstrateLoader: report?.requiresSubstrateLoader ?? false
                )
                modelContext.insert(stored)
                insertedCount += 1
            }
            if insertedCount > 0 {
                try? modelContext.save()
            }
        }
    }

    @MainActor
    private func deleteTweak(_ tweak: StoredTweak) {
        try? FileManager.default.removeItem(at: tweak.fileURL)
        modelContext.delete(tweak)
        try? modelContext.save()
    }
}
