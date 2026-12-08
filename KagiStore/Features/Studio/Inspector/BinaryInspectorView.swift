// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Storage
import SwiftUI
import UniformTypeIdentifiers

/// FairPlay and dependency inspection for one imported IPA or dylib.
struct BinaryInspectorView: View {
    let container: AppContainer

    @State private var report: FairPlayInspector.Report?
    @State private var machOReport: MachODependencyReport?
    @State private var fileName: String?
    @State private var showingImporter = false
    @State private var statusMessage: String?
    @State private var isInspecting = false

    var body: some View {
        List {
            Section {
                Button {
                    showingImporter = true
                } label: {
                    Label("Choose binary or IPA", systemImage: "doc.badge.gearshape")
                }
                .disabled(isInspecting)
                if isInspecting { ProgressView() }
            }

            if let report {
                Section("Encryption") {
                    LabeledContent("Slices", value: "\(report.slices.count)")
                    LabeledContent("Encrypted", value: "\(report.encryptedCount)")
                    LabeledContent("Status", value: report.isFairPlayEncrypted ? "FairPlay-encrypted" : "Decrypted")
                    ForEach(report.slices) { slice in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(slice.architecture).font(.subheadline.weight(.medium))
                            Text(slice.isEncrypted ? "cryptid \(slice.cryptID) · encrypted" : "cryptid 0 · decrypted")
                                .font(.caption)
                                .foregroundStyle(slice.isEncrypted ? .orange : .secondary)
                        }
                    }
                }
            }

            if let machOReport {
                Section("Dependencies") {
                    if machOReport.linkedLibraries.isEmpty {
                        Text("No dynamic libraries are linked.").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(machOReport.linkedLibraries, id: \.self) { dylib in
                            Text(dylib).font(.system(.caption, design: .monospaced))
                        }
                    }
                    if machOReport.requiresSubstrateLoader {
                        Label("Links CydiaSubstrate", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            if fileName == nil {
                Section {
                    ContentUnavailableView(
                        "Inspect a binary",
                        systemImage: "cpu",
                        description: Text(
                            "Choose a decrypted .app bundle, .dylib, or .ipa "
                                + "to review FairPlay status and linked libraries."
                        )
                    )
                }
            }
        }
        .navigationTitle("Binary Inspector")
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.data, .archive, UTType(filenameExtension: "ipa") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            Task { await inspect(result) }
        }
        .alert("Binary Inspector", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func inspect(_ result: Result<[URL], any Error>) async {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        _ = url.startAccessingSecurityScopedResource()
        defer { url.stopAccessingSecurityScopedResource() }
        isInspecting = true
        defer { isInspecting = false }
        do {
            let data = try BoundedFileReader.read(from: url, maximumSize: 512 * 1_024 * 1_024)
            report = try FairPlayInspector().inspect(data: data)
            machOReport = try TweakDependencyInspector().inspect(machOData: data)
            fileName = url.lastPathComponent
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
