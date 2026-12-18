import SwiftUI
import KagiStoreKit

/// Source management: add, reorder, disable, import, and export feeds.
struct SourcesView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @Environment(\.dismiss) private var dismiss

    @State private var newSourceURL = ""
    @State private var showImportSheet = false
    @State private var importText = ""
    @State private var exportText: String?
    @State private var showExportSheet = false

    var body: some View {
        NavigationStack {
            List {
                Section("Add a source") {
                    HStack {
                        TextField("https://example.com/feed.json", text: $newSourceURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Add") {
                            Task {
                                if let url = URL(string: newSourceURL.trimmingCharacters(in: .whitespaces)),
                                   url.scheme == "https" || url.scheme == "http" {
                                    await sourceStore.addSource(url: url)
                                    newSourceURL = ""
                                } else {
                                    sourceStore.importError = "Enter a valid http(s) URL."
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .disabled(newSourceURL.isEmpty)
                    }
                }

                if let error = sourceStore.importError {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                }

                Section {
                    ForEach(sourceStore.records) { record in
                        SourceRow(record: record)
                    }
                    .onMove { offsets, destination in
                        sourceStore.moveSource(from: offsets, to: destination)
                    }
                    .onDelete { offsets in
                        for offset in offsets {
                            sourceStore.removeSource(id: sourceStore.records[offset].feedURL)
                        }
                    }
                } header: {
                    HStack {
                        Text("Your sources")
                        Spacer()
                        if sourceStore.isRefreshing {
                            ProgressView()
                        }
                    }
                } footer: {
                    Text("\(sourceStore.catalog.appCount) apps across \(sourceStore.records.filter(\.isEnabled).count) enabled sources.")
                }
            }
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showImportSheet = true
                        } label: {
                            Label("Import list", systemImage: "square.and.arrow.down")
                        }
                        Button {
                            exportText = sourceStore.exportList(format: .text)
                            showExportSheet = true
                        } label: {
                            Label("Export as text", systemImage: "doc.plaintext")
                        }
                        Button {
                            exportText = sourceStore.exportList(format: .json)
                            showExportSheet = true
                        } label: {
                            Label("Export as JSON", systemImage: "doc.text")
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showImportSheet) {
                importSheet
            }
            .sheet(isPresented: $showExportSheet) {
                exportSheet
            }
        }
    }

    private var importSheet: some View {
        NavigationStack {
            TextEditor(text: $importText)
                .font(.system(.body, design: .monospaced))
                .padding()
                .navigationTitle("Import list")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") {
                            showImportSheet = false
                            importText = ""
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Import") {
                            Task { await sourceStore.importList(importText) }
                            importText = ""
                            showImportSheet = false
                        }
                        .disabled(importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
    }

    private var exportSheet: some View {
        NavigationStack {
            ScrollView {
                Text(exportText ?? "")
                    .font(.system(.footnote, design: .monospaced))
                    .padding()
                    .textSelection(.enabled)
            }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showExportSheet = false }
                }
            }
        }
    }
}

private struct SourceRow: View {
    let record: SourceRecord
    @EnvironmentObject private var sourceStore: SourceStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle(isOn: Binding(
                    get: { record.isEnabled },
                    set: { sourceStore.setEnabled($0, id: record.feedURL) }
                )) {
                    Text(record.displayName)
                        .font(.subheadline.weight(.medium))
                }
                .labelsHidden()
                Text(record.displayName)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if sourceStore.isRefreshing {
                    ProgressView()
                }
            }
            Text(record.feedURL.host ?? record.feedURL.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(spacing: 8) {
                if let refreshed = record.lastRefreshed {
                    Text("Updated \(Theme.shortDate(refreshed))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                if let error = record.lastError {
                    StatusPill(text: "refresh failed", color: Theme.danger)
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(Theme.danger)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
