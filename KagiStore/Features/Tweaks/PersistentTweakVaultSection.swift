//
//  PersistentTweakVaultSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers

struct PersistentTweakVaultSection: View {
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @State private var showingImporter = false
    @State private var importError: String?

    var body: some View {
        Section {
            TextField("com.example.app", text: Binding(
                get: { packageOptionsStore.targetBundleIdentifier },
                set: { packageOptionsStore.targetBundleIdentifier = $0 }
            ))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.system(.body, design: .monospaced))

            if packageOptionsStore.persistentTweakEntries.isEmpty {
                Text("No persistent tweaks assigned to this app.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(packageOptionsStore.persistentTweakEntries) { entry in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.name).lineLimit(1)
                            Text("\(entry.kind.uppercased()) · \(entry.byteCount.formatted()) bytes · SHA-256 \(entry.sha256.prefix(12))…")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Toggle("Enabled", isOn: Binding(
                            get: { entry.enabledBundleIdentifiers.contains(packageOptionsStore.targetBundleIdentifier) },
                            set: { packageOptionsStore.setPersistentInjection($0, entryID: entry.id) }
                        ))
                        .labelsHidden()
                    }
                    .contextMenu {
                        Button("Remove from this app", role: .destructive) {
                            packageOptionsStore.removePersistentInjection(entryID: entry.id)
                        }
                    }
                }
            }

            Button {
                showingImporter = true
            } label: {
                Label("Import persistent tweak", systemImage: "plus")
            }
            .disabled(packageOptionsStore.targetBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .alert("Tweak Vault", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )) {
                Button("OK", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
        } header: {
            Text("Per-app Tweak Vault")
        } footer: {
            Text("Assignments persist across launches and are isolated by bundle identifier. Payload integrity is checked again before signing. Supported payloads: validated .dylib and .deb files, plus dynamic .framework bundles. Framework symlinks and non-Mach-O executables are rejected.")
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.data, .folder, UTType("public.unix-library") ?? .data],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                if let error = packageOptionsStore.addPersistentInjection(url) {
                    importError = error
                }
            }
        }
    }
}
