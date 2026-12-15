// Copyright (c) KagiStore. All rights reserved.

import KagiStoreMachO
import SwiftUI
import UniformTypeIdentifiers

/// Read-only viewer for guest app bundles in a folder explicitly selected by the user.
/// Snapshots are metadata-only and are intentionally not Library signing/install records.
struct GuestApplicationsSnapshotSection: View {
    @AppStorage("library.externalGuestApplicationsBookmark") private var bookmarkStorage = ""
    @State private var showingFolderPicker = false
    @State private var isScanning = false
    @State private var scan: GuestApplicationsScan?

    var body: some View {
        Section {
            if let scan {
                switch scan.state {
                case .snapshot:
                    if scan.applications.isEmpty {
                        Text("No .app bundles were found in this folder.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(scan.applications) { application in
                        snapshotRow(application)
                    }
                case .staleBookmark:
                    Label("The saved folder permission expired. Select Applications again.", systemImage: "lock.slash")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                case .unreadable(let message):
                    Label("Applications folder unreadable: \(message)", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("Select a guest Applications folder to view app metadata as read-only snapshots.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button {
                    showingFolderPicker = true
                } label: {
                    Label(bookmarkStorage.isEmpty ? "Select Applications Folder" : "Change Folder", systemImage: "folder.badge.plus")
                }
                .disabled(isScanning)

                if !bookmarkStorage.isEmpty {
                    Button {
                        Task { await scanSavedFolder() }
                    } label: {
                        if isScanning { ProgressView().controlSize(.small) }
                        else { Label("Rescan", systemImage: "arrow.clockwise") }
                    }
                    .disabled(isScanning)
                }
            }
            Text("Guest bundles are snapshots only. They cannot be signed, installed, or added to the main Library queue.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } header: {
            Text("External Guest Applications · Read Only")
        }
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            do {
                let folder = try result.get().first
                guard let folder else { return }
                let bookmark = try GuestApplicationsScanner.makeBookmark(for: folder)
                bookmarkStorage = bookmark.base64EncodedString()
                Task { await scanSavedFolder() }
            } catch {
                scan = GuestApplicationsScan(
                    folderName: "Applications",
                    state: .unreadable(error.localizedDescription),
                    applications: []
                )
            }
        }
        .task {
            if scan == nil, !bookmarkStorage.isEmpty { await scanSavedFolder() }
        }
    }

    @ViewBuilder
    private func snapshotRow(_ application: GuestApplicationSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(application.displayName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                switch application.state {
                case .snapshot:
                    Text("Snapshot")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                case .unreadable:
                    Text("Unreadable")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }
            Text(application.bundleIdentifier ?? "Bundle identifier unavailable")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
            if application.marketingVersion != nil || application.buildNumber != nil {
                Text("Version \(application.marketingVersion ?? "—") · Build \(application.buildNumber ?? "—")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if case .unreadable(let detail) = application.state {
                Text(detail).font(.caption2).foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @MainActor
    private func scanSavedFolder() async {
        guard let data = Data(base64Encoded: bookmarkStorage) else {
            scan = GuestApplicationsScan(
                folderName: "Applications",
                state: .unreadable("Saved bookmark data is invalid."),
                applications: []
            )
            return
        }
        isScanning = true
        defer { isScanning = false }
        scan = await Task.detached(priority: .utility) {
            GuestApplicationsScanner.scan(bookmarkData: data)
        }.value
    }
}
