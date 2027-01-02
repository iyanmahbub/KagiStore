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

/// Form for the customization that rides along with the next signing run:
/// metadata edits, tweak injection, entitlement requests, and app groups.
/// Values are global until reset; imported payload files are session-only.
struct PackageOptionsSheet: View {
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @EnvironmentObject private var signingStore: SigningStore
    @Environment(\.dismiss) private var dismiss

    @State private var showInjectionImporter = false
    @State private var showIconImporter = false
    @State private var showEntitlementImporter = false
    @State private var iconImportError: String?
    @State private var injectionImportError: String?
    @State private var entitlementImportError: String?
    @State private var newEntitlementKey = ""
    @State private var newEntitlementValue = ""
    @State private var presetName = ""
    @State private var presetNotice: String?
    @State private var pendingPreset: PackageOptionsPreset?
    @State private var showingPresetApplyConfirmation = false

    var body: some View {
        NavigationStack {
            Form {
                presetsSection
                metadataSection
                entitlementSection
                previewSection
                appearanceSection
                iconSection
                trimmingSection
                injectionSection
                PersistentTweakVaultSection()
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
                allowedContentTypes: [.data, .folder, UTType("public.unix-library") ?? .data],
                allowsMultipleSelection: true
            ) { result in
                guard case .success(let urls) = result else { return }
                for url in urls {
                    if let error = packageOptionsStore.addInjection(url) {
                        injectionImportError = error
                    }
                }
            }
            .fileImporter(
                isPresented: $showEntitlementImporter,
                allowedContentTypes: [.propertyList, .xml],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                do {
                    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                    guard let size = (attributes[.size] as? NSNumber)?.intValue,
                        size > 0, size <= EntitlementOverrides.maximumImportedPropertyListBytes
                    else {
                        throw EntitlementOverrides.ValidationError.propertyListTooLarge
                    }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let data = try handle.read(upToCount: EntitlementOverrides.maximumImportedPropertyListBytes + 1) ?? Data()
                    try packageOptionsStore.importEntitlementOverrides(from: data)
                    entitlementImportError = nil
                } catch {
                    entitlementImportError =
                        "Choose a readable XML or binary entitlement plist under 512 KB with a dictionary at its root. Imported values are requests only and are still checked against the selected provisioning profile."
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
            .alert(
                "Icon",
                isPresented: Binding(
                    get: { iconImportError != nil },
                    set: { if !$0 { iconImportError = nil } })
            ) {
                Button("OK", role: .cancel) { iconImportError = nil }
            } message: {
                Text(iconImportError ?? "")
            }
            .confirmationDialog(
                "Apply saved package options?",
                isPresented: $showingPresetApplyConfirmation,
                titleVisibility: .visible
            ) {
                if let pendingPreset {
                    Button("Apply \(pendingPreset.name)") {
                        applyPreset(pendingPreset)
                    }
                }
                Button("Cancel", role: .cancel) { pendingPreset = nil }
            } message: {
                Text(
                    "This replaces current metadata, tweak-link settings, entitlement requests, and app-group selection. The current icon and imported tweak files are kept as-is; they are not stored in presets. Every signing run still checks requests against its trusted profile."
                )
            }
        }
    }

    private var presetsSection: some View {
        Section {
            HStack {
                TextField("Preset name", text: $presetName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                Button("Save") {
                    do {
                        try packageOptionsStore.savePreset(named: presetName)
                        presetName = ""
                        presetNotice = "Preset saved."
                    } catch {
                        presetNotice = error.localizedDescription
                    }
                }
                .disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let presetNotice {
                Text(presetNotice)
                    .font(.footnote)
                    .foregroundStyle(presetNotice == "Preset saved." ? Theme.success : Theme.danger)
            }
            if packageOptionsStore.presets.isEmpty {
                Text("Save metadata edits, tweak-link settings, entitlement requests, and app-group selection for reuse.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(packageOptionsStore.presets) { preset in
                    HStack {
                        Button {
                            pendingPreset = preset
                            showingPresetApplyConfirmation = true
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(preset.name)
                                    .foregroundStyle(.primary)
                                Text(
                                    "\(preset.appGroups.count) app group(s) · \(preset.entitlementOverrides == nil ? "no" : "saved") entitlement requests · tweak-link settings"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        Menu {
                            Button("Delete preset", role: .destructive) {
                                do {
                                    try packageOptionsStore.deletePreset(preset.id)
                                    presetNotice = "Preset deleted."
                                } catch {
                                    presetNotice = error.localizedDescription
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Preset actions")
                    }
                }
            }
        } header: {
            Text("Reusable configurations")
        } footer: {
            Text(
                "Up to 12 presets are saved on this device. The current icon and imported injection files are left untouched when applying a preset but are never saved in one; file access is session-only. Tweak-link settings are included. Entitlements and app groups remain requests only and are revalidated for every signing job."
            )
        }
    }

    private func applyPreset(_ preset: PackageOptionsPreset) {
        do {
            try packageOptionsStore.applyPreset(preset.id)
            pendingPreset = nil
            presetNotice = "Preset applied."
        } catch {
            presetNotice = error.localizedDescription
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

    private var entitlementSection: some View {
        Section {
            if packageOptionsStore.entitlementOverrideValues.isEmpty {
                Text("No additional entitlement requests.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(packageOptionsStore.entitlementOverrideValues.keys.sorted(), id: \.self) { key in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(key)
                                .font(.subheadline.monospaced())
                                .textSelection(.enabled)
                            Text(entitlementValueSummary(packageOptionsStore.entitlementOverrideValues[key]))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Button(role: .destructive) {
                            var values = packageOptionsStore.entitlementOverrideValues
                            values.removeValue(forKey: key)
                            try? packageOptionsStore.setEntitlementOverrides(values)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(key)")
                    }
                }
            }
            TextField("Entitlement key", text: $newEntitlementKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("String value", text: $newEntitlementValue)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Add or replace request", systemImage: "plus") {
                let key = newEntitlementKey.trimmingCharacters(in: .whitespacesAndNewlines)
                var values = packageOptionsStore.entitlementOverrideValues
                values[key] = newEntitlementValue
                do {
                    try packageOptionsStore.setEntitlementOverrides(values)
                    newEntitlementKey = ""
                    newEntitlementValue = ""
                    entitlementImportError = nil
                } catch {
                    entitlementImportError = "The entitlement request could not be encoded as a valid plist."
                }
            }
            .disabled(newEntitlementKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Import entitlement plist…", systemImage: "doc.badge.plus") {
                showEntitlementImporter = true
            }
            if let entitlementImportError {
                Text(entitlementImportError)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
            }
            Label(
                "Requests are not grants. The signing pipeline checks them against the selected profile and does not treat plist parsing as trust or signature verification.",
                systemImage: "checkmark.shield"
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        } header: {
            Text("Entitlement Requests")
        } footer: {
            Text(
                "Import accepts XML or binary property-list dictionaries up to 512 KB. Adding or replacing a value creates a string entitlement. Values persist with Package Options and are revalidated for every signing job."
            )
        }
    }

    private func entitlementValueSummary(_ value: Any?) -> String {
        guard let value else { return "Unknown value" }
        if let string = value as? String { return string }
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue ? "Boolean · true" : "Boolean · false"
        }
        if let number = value as? NSNumber { return "Number · \(number)" }
        if let array = value as? [Any] { return "Array · \(array.count) item(s)" }
        if let dictionary = value as? [String: Any] { return "Dictionary · \(dictionary.count) key(s)" }
        return String(describing: type(of: value))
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
                systemImage: "exclamationmark.shield"
            )
            .font(.footnote)
            .foregroundStyle(Theme.warning)
        } header: {
            Text("Change Preview")
        } footer: {
            Text(
                "These settings are planned edits, not changes to the selected IPA. The next signing run applies them to an isolated staging copy before signing. A failed edit or verifier produces no successful artifact; check Activity for the completed signed output and its separate export or OTA receipt."
            )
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
        if !packageOptionsStore.entitlementOverrideValues.isEmpty {
            changes.append(
                "Request \(packageOptionsStore.entitlementOverrideValues.count) entitlement(s); signer reconciles profile grants")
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
            Text(
                "The selected image is converted to PNG and applied to declared icon slots during repacking. It is session-only and the package must be re-signed."
            )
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
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: url.pathExtension.lowercased() == "appex" ? "puzzlepiece.extension" : "shippingbox")
                                .foregroundStyle(Theme.accent)
                            Text(url.lastPathComponent)
                                .font(.subheadline)
                                .lineLimit(1)
                            Toggle(
                                "Enabled",
                                isOn: Binding(
                                    get: {
                                        !(packageOptionsStore.injectionOptions.disabledPayloadNames?
                                            .contains(url.lastPathComponent) ?? false)
                                    },
                                    set: { enabled in
                                        var disabled = packageOptionsStore.injectionOptions.disabledPayloadNames ?? []
                                        if enabled {
                                            disabled.remove(url.lastPathComponent)
                                        } else {
                                            disabled.insert(url.lastPathComponent)
                                        }
                                        packageOptionsStore.injectionOptions.disabledPayloadNames =
                                            disabled.isEmpty ? nil : disabled
                                    })
                            )
                            .labelsHidden()
                            .accessibilityLabel("Enable \(url.lastPathComponent)")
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
                        if packageOptionsStore.injectionOptions.folder == .custom,
                            !["appex", "deb"].contains(url.pathExtension.lowercased())
                        {
                            TextField(
                                "App-relative path for this payload",
                                text: Binding(
                                    get: {
                                        packageOptionsStore.injectionOptions.customPathsByPayload?[url.lastPathComponent]
                                            ?? packageOptionsStore.injectionOptions.customRelativePath
                                            ?? "Frameworks/Injected"
                                    },
                                    set: { value in
                                        var paths = packageOptionsStore.injectionOptions.customPathsByPayload ?? [:]
                                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if trimmed.isEmpty {
                                            paths.removeValue(forKey: url.lastPathComponent)
                                        } else {
                                            paths[url.lastPathComponent] = trimmed
                                        }
                                        packageOptionsStore.injectionOptions.customPathsByPayload = paths.isEmpty ? nil : paths
                                    })
                            )
                            .font(.caption.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        }
                        if packageOptionsStore.injectionOptions.injectIntoExtensions,
                            !["appex", "deb"].contains(url.pathExtension.lowercased())
                        {
                            TextField(
                                "Target extensions (e.g. Widget.appex, Share.appex)",
                                text: Binding(
                                    get: {
                                        packageOptionsStore.injectionOptions.extensionTargetsByPayload?[url.lastPathComponent]?.joined(
                                            separator: ", ") ?? ""
                                    },
                                    set: { value in
                                        var targets = packageOptionsStore.injectionOptions.extensionTargetsByPayload ?? [:]
                                        let selected = value.split(separator: ",")
                                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                            .filter { !$0.isEmpty }
                                        if selected.isEmpty {
                                            targets.removeValue(forKey: url.lastPathComponent)
                                        } else {
                                            targets[url.lastPathComponent] = selected
                                        }
                                        packageOptionsStore.injectionOptions.extensionTargetsByPayload =
                                            targets.isEmpty ? nil : targets
                                    })
                            )
                            .font(.caption.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        }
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
                Text("Custom app-relative path").tag(InjectionOptions.Folder.custom)
            }
            if packageOptionsStore.injectionOptions.folder == .custom {
                TextField(
                    "Default folder (e.g. Frameworks/Injected)",
                    text: Binding(
                        get: { packageOptionsStore.injectionOptions.customRelativePath ?? "Frameworks/Injected" },
                        set: { packageOptionsStore.injectionOptions.customRelativePath = $0 }
                    )
                )
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            Toggle(
                "Also link into app extensions",
                isOn: $packageOptionsStore.injectionOptions.injectIntoExtensions)

            Button {
                showInjectionImporter = true
            } label: {
                Label("Add tweak file", systemImage: "plus")
            }
            .alert(
                "Tweak Payload",
                isPresented: Binding(
                    get: { injectionImportError != nil },
                    set: { if !$0 { injectionImportError = nil } })
            ) {
                Button("OK", role: .cancel) { injectionImportError = nil }
            } message: {
                Text(injectionImportError ?? "")
            }
        } header: {
            Text("Tweak injection")
        } footer: {
            Text(
                "Supported payloads are thin matching-architecture .dylibs, dynamic frameworks, resource .bundles, validated .appex extensions, and .deb packages containing these payloads. App extensions are placed in PlugIns/ (not linked as dylibs), must belong to the selected app's bundle-ID namespace, and require their own matching profile and authorized entitlements at signing. Custom paths are relative to the app bundle; each selected payload can override the default. A clean static dependency scan cannot guarantee runtime compatibility."
            )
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
