//
//  PackageOptionsSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import ImageIO
import CoreFoundation
import KagiStoreKit
import UniformTypeIdentifiers

/// Form for the customization that rides along with the next install:
/// metadata edits, tweak payloads, and app-group selection. The values
/// are global until reset; payload files are re-picked after a relaunch.
struct PackageOptionsSheet: View {
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @EnvironmentObject private var signingStore: SigningStore
    @Environment(\.dismiss) private var dismiss

    @State private var showInjectionImporter = false
    @State private var showIconImporter = false
    @State private var iconImportError: String?

    var body: some View {
        NavigationStack {
            Form {
                metadataSection
                previewSection
                appearanceSection
                iconSection
                trimmingSection
                injectionSection
                appGroupsSection
                Section {
                    Button("Reset to defaults", role: .destructive) {
                        packageOptionsStore.reset()
                    }
                } footer: {
                    Text("Changes apply to later signing runs and stay in effect until reset.")
                }
            }
            .navigationTitle("Package Options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showInjectionImporter,
                allowedContentTypes: [.data, UTType("public.unix-library") ?? .data],
                allowsMultipleSelection: true
            ) { result in
                guard case .success(let urls) = result else { return }
                for url in urls {
                    packageOptionsStore.addInjection(url)
                }
            }
            .fileImporter(
                isPresented: $showIconImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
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
                    else {
                        throw PackageEditor.EditError.invalidIcon
                    }
                    packageOptionsStore.options.iconPNG = png
                } catch {
                    iconImportError = "Choose a readable image under 15 MB. It will be converted to PNG and replaced during signing."
                }
            }
            .alert("Icon", isPresented: Binding(
                get: { iconImportError != nil },
                set: { if !$0 { iconImportError = nil } })) {
                    Button("OK", role: .cancel) { iconImportError = nil }
                } message: {
                    Text(iconImportError ?? "")
                }
        }
    }

    // MARK: - Metadata

    private var metadataSection: some View {
        Section("Identity") {
            TextField(
                "Display name",
                text: binding(\.displayName)
            )
            .autocorrectionDisabled()
            TextField(
                "Version",
                text: binding(\.version)
            )
            .keyboardType(.numbersAndPunctuation)
            TextField(
                "Build number",
                text: binding(\.buildVersion)
            )
            .keyboardType(.numbersAndPunctuation)
            TextField(
                "Bundle ID override",
                text: binding(\.bundleIdentifier)
            )
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            TextField(
                "Bundle ID suffix",
                text: binding(\.bundleIdentifierSuffix)
            )
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            TextField(
                "Minimum iOS",
                text: binding(\.minimumOS)
            )
            .keyboardType(.numbersAndPunctuation)
        }
    }

    private var previewSection: some View {
        Section {
            Label("Preview only · not applied yet", systemImage: "eye")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            if previewChanges.isEmpty {
                Text("No package edits selected.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(previewChanges, id: \.self) { change in
                    Label(change, systemImage: "pencil.line")
                        .font(.footnote)
                }
            }
            Label(
                "Editing changes the signed bytes. The original IPA signature is not preserved; the pipeline must re-sign and verify the resulting package.",
                systemImage: "exclamationmark.shield")
                .font(.footnote)
                .foregroundStyle(Theme.warning)
        } header: {
            Text("Change Preview")
        } footer: {
            Text("These settings are planned edits, not changes to the selected IPA. The next signing run applies them to an isolated staging copy before signing. A failed edit or verifier produces no successful artifact; check Activity for the completed signed output and its separate export or OTA receipt.")
        }
    }

    private var previewChanges: [String] {
        var changes: [String] = []
        let options = packageOptionsStore.options
        if let value = options.displayName { changes.append("Display name → \(value)") }
        if let value = options.bundleIdentifier { changes.append("Bundle ID → \(value)") }
        if let value = options.bundleIdentifierSuffix { changes.append("Bundle ID suffix → \(value)") }
        if let value = options.version { changes.append("Version → \(value)") }
        if let value = options.buildVersion { changes.append("Build → \(value)") }
        if let value = options.minimumOS { changes.append("Minimum iOS → \(value)") }
        if options.iconPNG != nil { changes.append("Replace app icon PNGs (session only)") }
        if options.appearance != .system { changes.append("Set interface style to \(options.appearance.rawValue)") }
        if options.fileSharing { changes.append("Enable file sharing") }
        if options.documentsInPlace { changes.append("Enable opening documents in place") }
        if options.proMotion { changes.append("Enable ProMotion support flag") }
        if options.iPadFullscreen { changes.append("Require full-screen iPad layout") }
        if options.removeURLSchemes { changes.append("Remove registered URL schemes") }
        if options.removePlugins { changes.append("Remove app extensions") }
        if options.removeWatch { changes.append("Remove Watch companion app") }
        if !packageOptionsStore.selectedAppGroups.isEmpty {
            changes.append("Request selected app groups; signer enforces profile grants")
        }
        if options.removeProvisioning { changes.append("Remove embedded profile before re-signing") }
        if !packageOptionsStore.injections.isEmpty {
            changes.append("Inject \(packageOptionsStore.injections.count) library payload(s)")
        }
        return changes
    }

    private var appearanceSection: some View {
        Section("Appearance") {
            Picker("Interface style", selection: $packageOptionsStore.options.appearance) {
                Text("System").tag(PackageEditOptions.Appearance.system)
                Text("Light").tag(PackageEditOptions.Appearance.light)
                Text("Dark").tag(PackageEditOptions.Appearance.dark)
            }
        }
    }

    private var iconSection: some View {
        Section {
            if packageOptionsStore.options.iconPNG != nil {
                Label("Replacement image is ready for the next signing run", systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.success)
                Button("Clear replacement image", role: .destructive) {
                    packageOptionsStore.options.iconPNG = nil
                }
            }
            Button {
                showIconImporter = true
            } label: {
                Label("Choose replacement image", systemImage: "photo")
            }
        } header: {
            Text("App Icon")
        } footer: {
            Text("The selected image is converted to PNG and applied to declared icon slots during repacking. It is session-only and the package must be re-signed.")
        }
    }

    private var trimmingSection: some View {
        Section("Trimming") {
            Toggle("Enable file sharing", isOn: $packageOptionsStore.options.fileSharing)
            Toggle(
                "Open documents in place",
                isOn: $packageOptionsStore.options.documentsInPlace)
            Toggle("Allow ProMotion", isOn: $packageOptionsStore.options.proMotion)
            Toggle(
                "Force fullscreen on iPad",
                isOn: $packageOptionsStore.options.iPadFullscreen)
            Toggle(
                "Remove URL schemes",
                isOn: $packageOptionsStore.options.removeURLSchemes)
            Toggle(
                "Strip embedded profile before signing",
                isOn: $packageOptionsStore.options.removeProvisioning)
        }
    }

    // MARK: - Injection

    private var injectionSection: some View {
        Section {
            if packageOptionsStore.injections.isEmpty {
                Text("No tweak files picked")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(packageOptionsStore.injections, id: \.self) { url in
                    HStack {
                        Image(systemName: "shippingbox")
                            .foregroundStyle(Theme.accent)
                        Text(url.lastPathComponent)
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer()
                        Button(role: .destructive) {
                            if let index = packageOptionsStore.injections.firstIndex(of: url) {
                                packageOptionsStore.removeInjections(at: IndexSet(integer: index))
                            }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(Theme.danger)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Picker(
                "Load path",
                selection: $packageOptionsStore.injectionOptions.loadPath
            ) {
                Text("@executable_path").tag(InjectionOptions.LoadPath.executablePath)
                Text("@rpath").tag(InjectionOptions.LoadPath.rpath)
            }
            Picker(
                "Placement",
                selection: $packageOptionsStore.injectionOptions.folder
            ) {
                Text("Frameworks").tag(InjectionOptions.Folder.frameworks)
                Text("App root").tag(InjectionOptions.Folder.root)
            }
            Toggle(
                "Also link into app extensions",
                isOn: $packageOptionsStore.injectionOptions.injectIntoExtensions)

            Button {
                showInjectionImporter = true
            } label: {
                Label("Add tweak file", systemImage: "plus")
            }
        } header: {
            Text("Tweak injection")
        } footer: {
            Text("Pick .dylib or .deb payloads. They are copied into the bundle and linked before signing.")
        }
    }

    // MARK: - App groups

    private var appGroupsSection: some View {
        let groups = packageOptionsStore.grantedAppGroups(from: signingStore.profiles)
        return Section {
            if groups.isEmpty {
                Text("No profile grants app groups")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(groups, id: \.self) { group in
                    Toggle(
                        group,
                        isOn: Binding(
                            get: { packageOptionsStore.selectedAppGroups.contains(group) },
                            set: { enabled in
                                if enabled {
                                    packageOptionsStore.selectedAppGroups.insert(group)
                                } else {
                                    packageOptionsStore.selectedAppGroups.remove(group)
                                }
                            })
                    )
                    .font(.caption)
                }
            }
        } header: {
            Text("App groups")
        } footer: {
            Text("Only the groups you keep are written into the signed entitlements; anything the profile does not grant is dropped.")
        }
    }

    // MARK: - Helpers

    /// Text-field binding over an optional string field, treating the
    /// empty field as "no change".
    private func binding(_ keyPath: WritableKeyPath<PackageEditOptions, String?>) -> Binding<String> {
        Binding(
            get: { packageOptionsStore.options[keyPath: keyPath] ?? "" },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                packageOptionsStore.options[keyPath: keyPath] = trimmed.isEmpty ? nil : trimmed
            })
    }
}
