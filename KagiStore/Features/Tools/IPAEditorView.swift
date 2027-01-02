//
//  IPAEditorView.swift
//  KagiStore
//
//  Copyright © 2027 KagiStore. All rights reserved.
//
import KagiStoreKit
import SwiftUI
import UIKit
import ImageIO
import CoreFoundation
import UniformTypeIdentifiers

/// A standalone, non-destructive IPA editor. It edits a private extracted copy,
/// validates the rebuilt archive, and imports the result through the normal
/// Library pipeline. Signing is deliberately a separate, explicit next step.
struct IPAEditorView: View {
    @EnvironmentObject private var libraryStore: LibraryStore
    @State private var sourceURL: URL?
    @State private var metadata: AppBundleInfo?
    @State private var displayName = ""
    @State private var bundleIdentifier = ""
    @State private var version = ""
    @State private var minimumOS = ""
    @State private var appearance: PackageEditOptions.Appearance = .system
    @State private var iconPNG: Data?
    @State private var isPickingIcon = false
    @State private var fileSharing = false
    @State private var documentsInPlace = false
    @State private var proMotion = false
    @State private var iPadFullscreen = false
    @State private var gameMode = false
    @State private var documentBrowser = false
    @State private var removeURLSchemes = false
    @State private var removePlugins = false
    @State private var removeWatch = false
    @State private var isPickingPackage = false
    @State private var isWorking = false
    @State private var outputURL: URL?
    @State private var errorMessage: String?
    @State private var statusMessage: String?

    private var hasChanges: Bool {
        guard let metadata else { return false }
        return displayName != metadata.displayName
            || bundleIdentifier != metadata.bundleIdentifier
            || version != metadata.versionString
            || fileSharing || documentsInPlace || proMotion || iPadFullscreen
            || !minimumOS.isEmpty || appearance != .system || iconPNG != nil
            || gameMode || documentBrowser || removeURLSchemes || removePlugins || removeWatch
    }

    var body: some View {
        Form {
            packageSection
            metadataSection
            capabilitiesSection
            removalSection
            exportSection
        }
        .navigationTitle("IPA Editor")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $isPickingPackage,
            allowedContentTypes: [
                UTType(filenameExtension: "ipa") ?? .archive,
                UTType(filenameExtension: "tipa") ?? .archive,
            ],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            Task { await loadPackage(url) }
        }
        .fileImporter(
            isPresented: $isPickingIcon,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard let size = (attributes[.size] as? NSNumber)?.intValue,
                    size > 0, size <= 15 * 1_024 * 1_024,
                    let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                    let thumbnail = CGImageSourceCreateThumbnailAtIndex(
                        source, 0,
                        [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceThumbnailMaxPixelSize: 1024,
                            kCGImageSourceShouldCacheImmediately: true,
                        ] as CFDictionary),
                    let png = UIImage(cgImage: thumbnail).pngData()
                else { throw PackageEditor.EditError.invalidIcon }
                iconPNG = png
            } catch {
                errorMessage = "Choose a readable image under 15 MB. The editor converts it to PNG before applying it."
            }
        }
        .alert(
            "IPA Editor",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var packageSection: some View {
        Section {
            Button {
                isPickingPackage = true
            } label: {
                Label(
                    sourceURL == nil ? "Choose IPA…" : "Choose another IPA…",
                    systemImage: "doc.badge.plus")
            }
            .disabled(isWorking)

            if let metadata {
                LabeledContent("App", value: metadata.displayName)
                LabeledContent("Bundle ID", value: metadata.bundleIdentifier)
                LabeledContent("Version", value: metadata.versionString)
            }
        } header: {
            Text("Source package")
        } footer: {
            Text("The source IPA is read-only. All edits are applied to an isolated copy.")
        }
    }

    private var metadataSection: some View {
        Section("App metadata") {
            TextField("Display name", text: $displayName)
                .textInputAutocapitalization(.never)
                .disabled(isWorking || metadata == nil)
            TextField("Bundle identifier", text: $bundleIdentifier)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isWorking || metadata == nil)
            TextField("Version", text: $version)
                .textInputAutocapitalization(.never)
                .disabled(isWorking || metadata == nil)
            TextField("Minimum iOS version (optional)", text: $minimumOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.numbersAndPunctuation)
                .disabled(isWorking || metadata == nil)
            Picker("Appearance", selection: $appearance) {
                Text("System").tag(PackageEditOptions.Appearance.system)
                Text("Light").tag(PackageEditOptions.Appearance.light)
                Text("Dark").tag(PackageEditOptions.Appearance.dark)
            }
            .disabled(isWorking || metadata == nil)
            Button {
                isPickingIcon = true
            } label: {
                Label(iconPNG == nil ? "Replace app icon…" : "Replace app icon (selected)", systemImage: "app")
            }
            .disabled(isWorking || metadata == nil)
            if iconPNG != nil {
                Button("Clear replacement icon", role: .destructive) { iconPNG = nil }
                    .disabled(isWorking)
            }
        }
    }

    private var capabilitiesSection: some View {
        Section {
            Toggle("Files sharing", isOn: $fileSharing)
            Toggle("Open documents in place", isOn: $documentsInPlace)
            Toggle("ProMotion frame rate", isOn: $proMotion)
            Toggle("iPad full screen", isOn: $iPadFullscreen)
            Toggle("Game Mode support", isOn: $gameMode)
            Toggle("Document browser", isOn: $documentBrowser)
        } header: {
            Text("Info.plist options")
        } footer: {
            Text("These change package declarations only. They do not grant runtime permissions or capabilities.")
        }
        .disabled(isWorking || metadata == nil)
    }

    private var removalSection: some View {
        Section {
            Toggle("Remove URL schemes", isOn: $removeURLSchemes)
            Toggle("Remove app extensions", isOn: $removePlugins)
            Toggle("Remove Watch companion", isOn: $removeWatch)
        } header: {
            Text("Package trimming")
        } footer: {
            Text("Removed components cannot be restored from the exported IPA. The edited package must be signed again.")
        }
        .disabled(isWorking || metadata == nil)
    }

    private var exportSection: some View {
        Section {
            Button {
                Task { await exportEditedPackage() }
            } label: {
                HStack {
                    if isWorking { ProgressView() }
                    Label(isWorking ? "Editing package…" : "Apply edits and import to Library", systemImage: "square.and.arrow.down")
                }
            }
            .disabled(metadata == nil || sourceURL == nil || !hasChanges || isWorking)

            if let statusMessage {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let outputURL {
                ShareLink(item: outputURL) {
                    Label("Share edited IPA", systemImage: "square.and.arrow.up")
                }
                Text(outputURL.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Export")
        } footer: {
            Text("The export is structurally checked before it is imported. Editing invalidates existing code signatures; this tool does not claim the package is installable until it is signed and verified.")
        }
    }

    @MainActor
    private func loadPackage(_ url: URL) async {
        isWorking = true
        errorMessage = nil
        statusMessage = nil
        outputURL = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            isWorking = false
        }
        do {
            let info = try await Task.detached(priority: .userInitiated) {
                try IPAInspector().inspect(contentsOf: url)
            }.value
            sourceURL = url
            metadata = info
            displayName = info.displayName
            bundleIdentifier = info.bundleIdentifier
            version = info.versionString
            minimumOS = ""
            appearance = .system
            iconPNG = nil
            statusMessage = "Package loaded. Choose the changes to apply."
        } catch {
            sourceURL = nil
            metadata = nil
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func exportEditedPackage() async {
        guard let sourceURL, metadata != nil, hasChanges, !isWorking else { return }
        isWorking = true
        errorMessage = nil
        statusMessage = nil
        outputURL = nil

        let options = PackageEditOptions(
            displayName: displayName == metadata?.displayName ? nil : displayName,
            version: version == metadata?.versionString ? nil : version,
            bundleIdentifier: bundleIdentifier == metadata?.bundleIdentifier ? nil : bundleIdentifier,
            minimumOS: minimumOS.isEmpty ? nil : minimumOS,
            appearance: appearance,
            fileSharing: fileSharing,
            documentsInPlace: documentsInPlace,
            proMotion: proMotion,
            iPadFullscreen: iPadFullscreen,
            gameMode: gameMode,
            documentBrowser: documentBrowser,
            removeURLSchemes: removeURLSchemes,
            removePlugins: removePlugins,
            removeWatch: removeWatch,
            iconPNG: iconPNG
        )
        let workspaceRoot = AppEnvironment.workspaceDirectory
            .appendingPathComponent("IPAEditorWorkspaces", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let exportDirectory = AppEnvironment.workspaceDirectory
            .appendingPathComponent("IPAEditorExports", isDirectory: true)
        let fileStem = Self.safeFileStem(displayName.isEmpty ? "Edited-App" : displayName)
        let destination = exportDirectory.appendingPathComponent(
            "\(fileStem)-edited-\(UUID().uuidString.prefix(8)).ipa")
        let scoped = sourceURL.startAccessingSecurityScopedResource()

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                let extracted = try IPAPackageWorkspace.extract(
                    from: sourceURL, into: workspaceRoot)
                defer { try? FileManager.default.removeItem(at: extracted) }
                let payload = extracted.appendingPathComponent("Payload", isDirectory: true)
                let apps = try FileManager.default.contentsOfDirectory(
                    at: payload,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                ).filter { $0.pathExtension.lowercased() == "app" }
                guard apps.count == 1 else {
                    throw IPAPackageWorkspace.WorkspaceError.packageStructure(
                        "The IPA must contain exactly one top-level Payload/*.app bundle.")
                }
                _ = try PackageEditor().apply(options, to: apps[0])
                return try IPAPackageWorkspace.repack(directory: extracted, to: destination)
            }.value
            if scoped { sourceURL.stopAccessingSecurityScopedResource() }
            outputURL = destination
            await libraryStore.importStagedPackage(at: destination)
            statusMessage = "Edits applied. The rebuilt package passed archive checks and was imported into Library."
            metadata = result
        } catch {
            if scoped { sourceURL.stopAccessingSecurityScopedResource() }
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }

    private static func safeFileStem(_ value: String) -> String {
        let cleaned = String(value.map { character in
            character.isLetter || character.isNumber || character == "-" || character == "_"
                ? character : "-"
        })
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return String((cleaned.isEmpty ? "Edited-App" : cleaned).prefix(64))
    }
}
