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
    @State private var dependencyReview: PersistentDebDependencyReview?

    var body: some View {
        Section {
            TextField(
                "com.example.app",
                text: Binding(
                    get: { packageOptionsStore.targetBundleIdentifier },
                    set: { packageOptionsStore.targetBundleIdentifier = $0 }
                )
            )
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
                        Toggle(
                            "Enabled",
                            isOn: Binding(
                                get: { entry.enabledBundleIdentifiers.contains(packageOptionsStore.targetBundleIdentifier) },
                                set: { packageOptionsStore.setPersistentInjection($0, entryID: entry.id) }
                            )
                        )
                        .labelsHidden()
                    }
                    .contextMenu {
                        Button("Remove from this app", role: .destructive) {
                            packageOptionsStore.removePersistentInjection(entryID: entry.id)
                        }
                    }
                }
            }

            if let dependencyReview {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Selected .deb dependency review")
                        .font(.subheadline.weight(.semibold))
                    if let result = dependencyReview.result {
                        if !result.installationOrder.isEmpty {
                            Text("Dependency-first order: " + result.installationOrder.joined(separator: " → "))
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                        ForEach(result.findings) { finding in
                            Label {
                                Text(finding.message)
                                    .font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(
                                    systemName: finding.kind == .missingDependency
                                        ? "exclamationmark.triangle"
                                        : "xmark.octagon.fill"
                                )
                                .foregroundStyle(
                                    finding.kind == .missingDependency
                                        ? Theme.warning : Theme.danger)
                            }
                        }
                    }
                    ForEach(dependencyReview.unreadablePackageNames, id: \.self) { name in
                        Label("Could not inspect \(name); signing will reject this package.", systemImage: "xmark.octagon.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.danger)
                    }
                    if dependencyReview.result?.findings.isEmpty == true
                        && dependencyReview.unreadablePackageNames.isEmpty
                    {
                        Label("No missing or conflicting selected dependencies found.", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(Theme.success)
                    }
                    Text(
                        "Missing dependencies must be imported into this app's selected tweak set. Conflicts and dependency cycles must be resolved before signing. KagiStore does not download or execute package maintainer scripts."
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }

            Button {
                showingImporter = true
            } label: {
                Label("Import persistent tweak", systemImage: "plus")
            }
            .disabled(packageOptionsStore.targetBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .alert(
                "Tweak Vault",
                isPresented: Binding(
                    get: { importError != nil },
                    set: { if !$0 { importError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
        } header: {
            Text("Per-app Tweak Vault")
        } footer: {
            Text(
                "Assignments persist across launches and are isolated by bundle identifier. Payload integrity is checked again before signing. Supported payloads: validated .dylib, .deb, dynamic .framework, resource .bundle and host-compatible .appex bundles. An .appex must use the selected app's bundle-ID namespace and receives its own profile/entitlement check at signing. Symbolic links and malformed bundle metadata are rejected."
            )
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
        .task(
            id: packageOptionsStore.targetBundleIdentifier
                + packageOptionsStore.persistentTweakEntries
                .map { "\($0.sha256):\($0.enabledBundleIdentifiers.contains(packageOptionsStore.targetBundleIdentifier))" }
                .joined(separator: "|")
        ) {
            dependencyReview = await packageOptionsStore.loadPersistentDebDependencyReview()
        }
    }
}
