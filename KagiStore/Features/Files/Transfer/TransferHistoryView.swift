// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

/// Lists packages received over Wi-Fi transfer and imported into the app.
///
/// The active transfer portal writes to the selected inbox or tweak-vault directory; this view
/// reports what landed and when, and lets the user delete a received file or bundle.
struct TransferHistoryView: View {
    let container: AppContainer

    @State private var entries: [Entry] = []
    @State private var pendingDelete: Entry?
    @State private var statusMessage: String?

    struct Entry: Identifiable, Equatable {
        let id: String
        let url: URL
        let destination: String
        let isDirectory: Bool
        let sizeBytes: Int64
        let modifiedAt: Date

        var name: String { url.lastPathComponent }
        var kind: String { url.pathExtension.lowercased() }
        var sizeDescription: String {
            ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
        }
    }

    var body: some View {
        List {
            if entries.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No transferred files",
                        systemImage: "tray",
                        description: Text(
                            "Upload files through the Wi-Fi Transfer portal "
                                + "or drag them into the WebDAV share."
                        )
                    )
                }
            } else {
                Section {
                    LabeledContent("Files", value: "\(entries.count)")
                    LabeledContent("Total size", value: ByteCountFormatter.string(
                        fromByteCount: entries.reduce(0) { $0 + $1.sizeBytes },
                        countStyle: .file
                    ))
                }
                Section {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: icon(for: entry.kind))
                                    .foregroundStyle(.tint)
                                Text(entry.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Text(entry.isDirectory ? "Folder" : entry.sizeDescription)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            HStack {
                                Text(entry.destination)
                                Spacer()
                                Text(entry.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                            }
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                pendingDelete = entry
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } header: { Text("Received") }
            }
        }
        .navigationTitle("Received Files")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    reload()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        }
        .task { reload() }
        .refreshable { reload() }
        .confirmationDialog(
            "Delete \(pendingDelete?.name ?? "file")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let pendingDelete {
                    try? FileManager.default.removeItem(at: pendingDelete.url)
                    reload()
                }
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        }
        .alert("Transferred Files", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func icon(for kind: String) -> String {
        switch kind {
        case "ipa": "shippingbox.fill"
        case "deb": "cube.box.fill"
        case "dylib", "framework", "bundle", "appex": "puzzlepiece.extension.fill"
        case "kgbackup", "kagibackup": "lock.doc.fill"
        case "p12", "mobileprovision": "checkmark.seal.fill"
        default: "doc.fill"
        }
    }

    private func reload() {
        let fileManager = FileManager.default
        let roots = [
            ("Library Inbox", container.importedArchivesDirectory),
            ("Tweak Vault", container.tweakVaultDirectory)
        ]
        let keys: [URLResourceKey] = [
            .fileSizeKey,
            .contentModificationDateKey,
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey
        ]
        entries = roots.flatMap { destination, directory -> [Entry] in
            guard let contents = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }
            return contents.compactMap { url in
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isSymbolicLink != true,
                      values.isDirectory == true || values.isRegularFile == true else {
                    return nil
                }
                return Entry(
                    id: url.standardizedFileURL.path,
                    url: url,
                    destination: destination,
                    isDirectory: values.isDirectory == true,
                    sizeBytes: Int64(values.fileSize ?? 0),
                    modifiedAt: values.contentModificationDate ?? .distantPast
                )
            }
        }
        .sorted { $0.modifiedAt > $1.modifiedAt }
    }

}
