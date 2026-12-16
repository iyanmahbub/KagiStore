// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreMachO
import Signing
import Storage
import SwiftData
import SwiftUI

/// Creates 1–20 unique, unsigned clone archives from a Library IPA.
struct BatchCloneSheet: View {
    let app: StoredLibraryApp
    let existingApps: [StoredLibraryApp]
    let container: AppContainer

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var baseSuffix = "copy"
    @State private var cloneCount = 1
    @State private var stripsWatchApps = true
    @State private var stripsLocalizations = true
    @State private var isCloning = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("App", value: app.name)
                    Text(app.bundleIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } header: { Text("Source IPA") }

                Section {
                    Stepper("Create \(cloneCount) clone\(cloneCount == 1 ? "" : "s")", value: $cloneCount, in: 1...20)
                    TextField("Suffix base", text: $baseSuffix)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("Remove Watch companions", isOn: $stripsWatchApps)
                    Toggle("Trim unused localizations", isOn: $stripsLocalizations)
                    Label("Estimated output: \(estimatedBatchSize)", systemImage: "externaldrive")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: { Text("Batch") }

                Section {
                    Label(
                        "Generated archives are unsigned. Open each clone in the Library "
                            + "and sign it before installation.",
                        systemImage: "info.circle"
                    )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if app.isFairPlayEncrypted {
                        Label("This source is FairPlay encrypted; cloning will not decrypt it.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if let errorMessage {
                        Text(errorMessage).font(.footnote).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Batch Clone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isCloning)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await createClones() }
                    } label: {
                        if isCloning { ProgressView() } else { Text("Create") }
                    }
                    .disabled(isCloning || baseSuffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var estimatedBatchSize: String {
        guard let source = app.resolvedOriginalArchiveURL ?? app.resolvedArchiveURL,
              let sourceSize = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            return "Unavailable"
        }
        let total = Int64(sourceSize) * Int64(cloneCount)
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    @MainActor
    private func createClones() async {
        guard let archiveURL = app.resolvedOriginalArchiveURL ?? app.resolvedArchiveURL,
              FileManager.default.fileExists(atPath: archiveURL.path) else {
            errorMessage = "The source IPA is no longer available in local storage."
            return
        }
        isCloning = true
        errorMessage = nil
        defer { isCloning = false }

        let baseBundleIdentifier = app.bundleIdentifier.components(separatedBy: ".clone.").first ?? app.bundleIdentifier
        let suffixes = AppCloner.existingSuffixes(bundleIdentifier: baseBundleIdentifier, clones: existingApps)
        let outputDirectory = container.importedArchivesDirectory
        let requestedCount = cloneCount
        let requestedSuffix = baseSuffix
        let stripWatch = stripsWatchApps
        let stripLocalizations = stripsLocalizations

        do {
            let artifacts = try await Task.detached(priority: .userInitiated) {
                try AppCloner().cloneBatch(
                    archiveURL: archiveURL,
                    originalBundleIdentifier: baseBundleIdentifier,
                    baseSuffix: requestedSuffix,
                    count: requestedCount,
                    outputDirectory: outputDirectory,
                    existingSuffixes: suffixes,
                    stripWatchApps: stripWatch,
                    stripUnusedLocalizations: stripLocalizations
                )
            }.value
            for artifact in artifacts {
                modelContext.insert(StoredLibraryApp(
                    name: "\(app.name) · \(artifact.suffix)",
                    bundleIdentifier: artifact.bundleIdentifier,
                    version: app.version,
                    sourceID: app.sourceID,
                    originKind: "imported",
                    archiveURL: artifact.archiveURL,
                    originalArchiveURL: artifact.archiveURL,
                    minimumOSVersion: app.minimumOSVersion,
                    isFairPlayEncrypted: app.isFairPlayEncrypted,
                    cloneSuffix: artifact.suffix
                ))
            }
            try modelContext.save()
            await container.indexLibraryForSpotlight()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
