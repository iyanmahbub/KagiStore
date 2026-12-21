//
//  PackageOptionsSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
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

    var body: some View {
        NavigationStack {
            Form {
                metadataSection
                appearanceSection
                trimmingSection
                injectionSection
                appGroupsSection
                Section {
                    Button("Reset to defaults", role: .destructive) {
                        packageOptionsStore.reset()
                    }
                } footer: {
                    Text("Changes apply to the next install and stay in effect until reset.")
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

    private var appearanceSection: some View {
        Section("Appearance") {
            Picker("Interface style", selection: $packageOptionsStore.options.appearance) {
                Text("System").tag(PackageEditOptions.Appearance.system)
                Text("Light").tag(PackageEditOptions.Appearance.light)
                Text("Dark").tag(PackageEditOptions.Appearance.dark)
            }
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
