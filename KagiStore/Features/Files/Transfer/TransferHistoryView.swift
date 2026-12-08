// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

/// Lists packages received over Wi-Fi transfer and imported into the app.
///
/// The portal and WebDAV server write into `ImportedIPAs`; this view reports what landed,
/// when, and lets the user hand a received file to signing or delete it.
struct TransferHistoryView: View {
    let container: AppContainer

    @State private var entries: [Entry] = []
    @State private var pendingDelete: Entry?
    @State private var statusMessage: String?

    struct Entry: Identifiable, Equatable {
        let id: UUID
        let url: URL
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
                Section("Received") {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: icon(for: entry.kind))
                                    .foregroundStyle(.tint)
                                Text(entry.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Text(entry.sizeDescription)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.modifiedAt.formatted(date: .abbreviated, time: .shortened))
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
                }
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
        case "dylib": "puzzlepiece.extension.fill"
        case "p12", "mobileprovision": "checkmark.seal.fill"
        default: "doc.fill"
        }
    }

    private func reload() {
        let directory = container.importedArchivesDirectory
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            entries = []
            return
        }
        entries = contents.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard let size = values?.fileSize else { return nil }
            return Entry(
                id: UUID(),
                url: url,
                sizeBytes: Int64(size),
                modifiedAt: values?.contentModificationDate ?? .distantPast
            )
        }
        .sorted { $0.modifiedAt > $1.modifiedAt }
    }
}
