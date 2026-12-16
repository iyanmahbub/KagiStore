// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Imports newline URL lists or JSON source exports and shares portable source lists.
struct SourceTransferSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @State private var showingImporter = false
    @State private var jsonExportURL: URL?
    @State private var textExportURL: URL?
    @State private var statusMessage: String?
    let onImport: ([SourceTransferEntry]) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Prepare JSON export", systemImage: "doc.text") {
                        prepareJSONExport()
                    }
                    if let jsonExportURL {
                        ShareLink(item: jsonExportURL) {
                            Label("Share JSON source list", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button("Prepare text export", systemImage: "text.alignleft") {
                        prepareTextExport()
                    }
                    if let textExportURL {
                        ShareLink(item: textExportURL) {
                            Label("Share URL list", systemImage: "square.and.arrow.up")
                        }
                    }
                } header: { Text("Export · \(sources.count) sources") }

                Section {
                    Button("Choose JSON or text list", systemImage: "square.and.arrow.down") {
                        showingImporter = true
                    }
                    Text("Duplicate URLs are skipped. JSON exports may include names and backup mirrors.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: { Text("Import") }
                if let statusMessage {
                    Section { Text(statusMessage) } header: { Text("Import Result") }
                }
            }
            .navigationTitle("Source Lists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.json, .plainText],
            allowsMultipleSelection: false
        ) { result in
            importSourceList(result)
        }
        .presentationDetents([.medium, .large])
    }

    private func prepareJSONExport() {
        let entries = sources.map {
            SourceTransferEntry(name: $0.name, url: $0.url, mirrorURL: $0.mirrorURL)
        }
        do {
            jsonExportURL = try writeExport(
                SourceListTransfer().encodeJSON(entries),
                fileExtension: "json"
            )
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func prepareTextExport() {
        let entries = sources.map {
            SourceTransferEntry(name: $0.name, url: $0.url, mirrorURL: $0.mirrorURL)
        }
        do {
            let data = Data(try SourceListTransfer().encodeText(entries).utf8)
            textExportURL = try writeExport(data, fileExtension: "txt")
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func writeExport(_ data: Data, fileExtension: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-Sources-\(UUID().uuidString).\(fileExtension)")
        try data.write(to: url, options: .atomic)
        return url
    }

    private func importSourceList(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        let hasScope = url.startAccessingSecurityScopedResource()
        defer { if hasScope { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            let result = try SourceListTransfer().parse(data: data)
            onImport(result.entries)
            statusMessage = "Found \(result.entries.count) unique source(s); "
                + "skipped \(result.duplicateCount) duplicate(s)."
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
