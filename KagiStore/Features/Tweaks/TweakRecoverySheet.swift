//
//  TweakRecoverySheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import KagiStoreKit
import SwiftUI
import UniformTypeIdentifiers

/// Finds tweak payloads carried by a package and saves selected, supported payloads
/// into the persistent vault for the explicitly selected target app.
///
/// The scan runs off the main actor and its extracted copy is deleted when the
/// sheet closes, whatever happened in between: a recovery attempt should never be
/// the reason a workspace grows without bound.
struct TweakRecoverySheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore

    @State private var isImportingPackage = false
    @State private var phase: Phase = .idle
    @State private var selected: Set<String> = []
    @State private var addedCount = 0
    @State private var failureMessage: String?

    private enum Phase: Equatable {
        case idle
        case scanning(String)
        case scanned(TweakRecovery.Scan)
    }

    var body: some View {
        NavigationStack {
            List {
                PersistentTweakVaultSection()
                switch phase {
                case .idle:
                    Section {
                        Button {
                            isImportingPackage = true
                        } label: {
                            Label("Choose an IPA", systemImage: "doc.badge.plus")
                        }
                    } footer: {
                        Text(
                            "KagiStore unpacks the IPA into its own workspace, lists the "
                                + ".dylib, .framework, .bundle, .deb and .appex payloads it "
                                + "already carries, and deletes the unpacked copy when you "
                                + "close this sheet."
                        )
                    }
                case .scanning(let name):
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Scanning \(name)…")
                                .foregroundStyle(.secondary)
                        }
                    }
                case .scanned(let scan):
                    if scan.candidates.isEmpty {
                        Section {
                            ContentUnavailableView(
                                "No payloads found",
                                systemImage: "shippingbox",
                                description: Text(
                                    "This package does not carry a tweak, framework, resource "
                                        + "bundle or extension that KagiStore can recover."
                                )
                            )
                        }
                    } else {
                        candidatesSection(scan)
                        addSection(scan)
                    }
                    Section {
                        Button("Choose another IPA") {
                            cleanup(scan)
                            phase = .idle
                            selected = []
                            isImportingPackage = true
                        }
                    }
                }
            }
            .navigationTitle("Recover Tweaks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $isImportingPackage,
                allowedContentTypes: PackageFileTypes.all,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    scan(url)
                case .failure(let error):
                    failureMessage = error.localizedDescription
                }
            }
            .alert(
                "Recovery failed",
                isPresented: Binding(
                    get: { failureMessage != nil },
                    set: { if !$0 { failureMessage = nil } })
            ) {
                Button("OK", role: .cancel) { failureMessage = nil }
            } message: {
                Text(failureMessage ?? "")
            }
            .onDisappear {
                if case .scanned(let scan) = phase { cleanup(scan) }
            }
        }
    }

    @ViewBuilder
    private func candidatesSection(_ scan: TweakRecovery.Scan) -> some View {
        Section {
            ForEach(scan.candidates) { candidate in
                Button {
                    guard candidate.isInjectable else { return }
                    if selected.contains(candidate.id) {
                        selected.remove(candidate.id)
                    } else {
                        selected.insert(candidate.id)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(
                            systemName: selected.contains(candidate.id)
                                ? "checkmark.circle.fill" : "circle"
                        )
                        .foregroundStyle(
                            candidate.isInjectable
                                ? (selected.contains(candidate.id) ? Theme.accent : .secondary)
                                : Color.secondary.opacity(0.4)
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.name)
                                .lineLimit(1)
                                .foregroundStyle(candidate.isInjectable ? .primary : .secondary)
                            Text(subtitle(for: candidate))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(candidate.sizeText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(!candidate.isInjectable)
            }
        } header: {
            Text("\(scan.candidates.count) payload(s) in \(scan.appDirectory.lastPathComponent)")
        } footer: {
            Text(
                "A resource .bundle is copied as app data. An .appex can be recovered only "
                    + "when its bundle identifier belongs to the selected app; signing still "
                    + "requires a separate matching provisioning profile and authorized entitlements."
            )
        }
    }

    private func subtitle(for candidate: RecoverableTweak) -> String {
        let location = candidate.folder.isEmpty ? "app root" : candidate.folder
        let kind = candidate.kind == .appex ? "extension" : candidate.kind.rawValue
        return candidate.isInjectable ? "\(kind) · \(location)" : "\(kind) · not injectable"
    }

    @ViewBuilder
    private func addSection(_ scan: TweakRecovery.Scan) -> some View {
        Section {
            Button {
                addSelected(from: scan)
            } label: {
                Label(
                    selected.isEmpty
                        ? "Select payloads to add"
                        : "Save \(selected.count) payload(s) to per-app vault",
                    systemImage: "plus.circle")
            }
            .disabled(selected.isEmpty)
            if addedCount > 0 {
                Label(
                    "\(addedCount) payload(s) saved to the persistent vault for the selected app.",
                    systemImage: "checkmark.seal"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func scan(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        phase = .scanning(url.lastPathComponent)
        selected = []
        addedCount = 0
        let workspace = AppEnvironment.workspaceDirectory
            .appendingPathComponent("TweakRecovery", isDirectory: true)
        Task {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try TweakRecovery.scan(packageURL: url, workspaceRoot: workspace)
                }.value
                if case .scanned(let previous) = phase { cleanup(previous) }
                phase = .scanned(result)
            } catch {
                phase = .idle
                failureMessage = error.localizedDescription
            }
        }
    }

    private func addSelected(from scan: TweakRecovery.Scan) {
        var added = 0
        var firstError: String?
        for candidate in scan.candidates where selected.contains(candidate.id) {
            do {
                let copied = try TweakRecovery.copy(
                    candidate, fromAppDirectory: scan.appDirectory,
                    into: FileManager.default.temporaryDirectory.appendingPathComponent(
                        "TweakRecoveryPicked-\(UUID().uuidString)", isDirectory: true))
                let importError = packageOptionsStore.addPersistentInjection(copied)
                // The vault owns its own verified copy. Always remove the
                // temporary recovery staging directory after the import attempt.
                try? FileManager.default.removeItem(at: copied.deletingLastPathComponent())
                if let importError {
                    if firstError == nil { firstError = importError }
                } else {
                    added += 1
                }
            } catch {
                if firstError == nil { firstError = error.localizedDescription }
            }
        }
        addedCount += added
        selected = []
        if let firstError {
            failureMessage = added > 0 ? "\(added) added. \(firstError)" : firstError
        }
    }

    private func cleanup(_ scan: TweakRecovery.Scan) {
        try? FileManager.default.removeItem(at: scan.packageRoot)
    }
}
