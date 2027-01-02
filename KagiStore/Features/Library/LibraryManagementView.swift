//
//  LibraryManagementView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Storage, derived package lifecycle, and persistent recovery journal inside
/// the existing Library flow; this does not add a top-level tab.
struct LibraryManagementView: View {
    @EnvironmentObject private var libraryStore: LibraryStore
    @ObservedObject var manager: LibraryManagementStore

    @State private var historyFilter = "all"
    @State private var filePendingDeletion: LibraryManagementStore.StorageFile?
    @State private var showingDeleteConfirmation = false
    @State private var notice: String?

    private var visibleRecords: [LibraryManagementStore.Record] {
        manager.records.reversed().filter {
            historyFilter == "all" || $0.operation.rawValue == historyFilter
        }
    }

    var body: some View {
        List {
            storageSection
            lifecycleSection
            duplicateSection
            cleanupSection
            historySection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Library management")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await manager.refresh(entries: libraryStore.entries) }
                } label: {
                    if manager.isScanning { ProgressView() } else { Label("Rescan storage", systemImage: "arrow.clockwise") }
                }
                .disabled(manager.isScanning)
            }
        }
        .task {
            manager.load()
            await manager.refresh(entries: libraryStore.entries)
        }
        .onChange(of: libraryStore.revision) { _, _ in
            Task { await manager.refresh(entries: libraryStore.entries) }
        }
        .confirmationDialog(
            "Delete this unreferenced package archive?",
            isPresented: $showingDeleteConfirmation, titleVisibility: .visible
        ) {
            Button("Delete archive", role: .destructive) {
                guard let filePendingDeletion else { return }
                let removed = manager.deleteOrphanedArchive(
                    fileID: filePendingDeletion.id, entries: libraryStore.entries)
                notice =
                    removed
                    ? (manager.persistenceError == nil
                        ? "The unreferenced archive was removed and filesystem absence was verified."
                        : "The archive was removed and verified, but history finalization failed. Preserve the interrupted history entry and retry only after history storage is repaired.")
                    : "The archive could not be verified or removed. No successful cleanup was recorded."
                Task { await manager.refresh(entries: libraryStore.entries) }
                self.filePendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { filePendingDeletion = nil }
        } message: {
            Text(
                "Only a regular archive with a verified digest and no current or historical Library reference can be removed. This action cannot be undone."
            )
        }
        .alert(
            "Library management",
            isPresented: Binding(
                get: { notice != nil }, set: { if !$0 { notice = nil } })
        ) {
            Button("OK", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    private var storageSection: some View {
        Section("Managed storage") {
            if manager.isScanning {
                ProgressView("Inspecting Library files…")
            } else if let snapshot = manager.snapshot {
                LabeledContent("Managed files", value: "\(snapshot.files.count)")
                LabeledContent("Total", value: Theme.byteCount(snapshot.totalBytes))
                LabeledContent("Current retained packages", value: Theme.byteCount(snapshot.retainedBytes))
                LabeledContent("Superseded / lineage archives", value: Theme.byteCount(snapshot.archivedBytes))
                LabeledContent("Signed exports", value: Theme.byteCount(snapshot.exportBytes))
                LabeledContent("Downloads and staging", value: Theme.byteCount(snapshot.stagingBytes))
                LabeledContent("Unreferenced archives", value: Theme.byteCount(snapshot.orphanBytes))
                if snapshot.omittedFileCount > 0 || snapshot.digestOmittedCount > 0 {
                    Label(
                        "Inventory is partial: \(snapshot.omittedFileCount) file(s) beyond the scan bound; \(snapshot.digestOmittedCount) package digest(s) not computed.",
                        systemImage: "questionmark.circle"
                    )
                    .font(.caption).foregroundStyle(Theme.warning)
                }
                ForEach(snapshot.scanWarnings, id: \.self) { warning in
                    Text(warning).font(.caption).foregroundStyle(Theme.warning)
                }
                Text(
                    "Last scanned \(snapshot.scannedAt.formatted(date: .abbreviated, time: .shortened)). Package files are never deleted based only on age."
                )
                .font(.caption2).foregroundStyle(.secondary)
            } else if let scanError = manager.scanError {
                Label(scanError, systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Theme.warning)
            } else {
                ContentUnavailableView("Storage inventory unavailable", systemImage: "externaldrive")
            }
            if let persistenceError = manager.persistenceError {
                Label(persistenceError, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
        }
    }

    private var lifecycleSection: some View {
        Section("Package lifecycle · separate from device installation") {
            if manager.snapshot?.lifecycle.isEmpty != false {
                Text("No retained Library package records are available to inspect.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(manager.snapshot?.lifecycle ?? []) { item in
                DisclosureGroup {
                    if let digest = item.packageSHA256 {
                        LabeledContent("SHA-256", value: digest)
                            .font(.caption2.monospaced())
                    }
                    if let bytes = item.byteCount {
                        LabeledContent("Package size", value: Theme.byteCount(bytes))
                    }
                    if let summary = item.validationSummary {
                        Text(summary).font(.caption).foregroundStyle(.secondary)
                    }
                    if item.flags.contains(.missingUnavailable) {
                        Text(
                            "The package file is missing, invalid, or validation evidence is unavailable. Device installation state is not inferred from this package record."
                        )
                        .font(.caption).foregroundStyle(Theme.warning)
                    }
                    if item.flags.contains(.modifiedOrRepacked) {
                        Text(
                            "Current bytes differ from a persisted lineage or validation digest. Revalidate before signing, exporting, or replacing."
                        )
                        .font(.caption).foregroundStyle(Theme.warning)
                    }
                    if item.flags.contains(.supersededArchived) {
                        Text("Older artifacts remain referenced by package lineage and are protected from cleanup.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Validate current retained package") {
                        Task {
                            _ = await libraryStore.validateRetainedPackage(bundleIdentifier: item.bundleIdentifier)
                            await manager.refresh(entries: libraryStore.entries)
                        }
                    }
                    .disabled(libraryStore.entries.first(where: { $0.bundleIdentifier == item.bundleIdentifier })?.packageURL == nil)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.packageName).font(.subheadline.weight(.semibold))
                        Text(item.bundleIdentifier).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        ViewThatFits(in: .horizontal) {
                            HStack { flagPills(item.flags) }
                            VStack(alignment: .leading) { flagPills(item.flags) }
                        }
                    }
                }
            }
        }
    }

    private var duplicateSection: some View {
        Section("Duplicate content") {
            if let snapshot = manager.snapshot, !snapshot.duplicateGroups.isEmpty {
                ForEach(snapshot.duplicateGroups) { group in
                    DisclosureGroup {
                        Text("SHA-256 · \(group.packageSHA256)")
                            .font(.caption2.monospaced()).textSelection(.enabled)
                        Text(
                            "Potentially reclaimable duplicate copies: \(Theme.byteCount(group.duplicateBytes)). Files are preserved automatically; review lineage and remove only unreferenced archives."
                        )
                        .font(.caption).foregroundStyle(.secondary)
                        ForEach(group.files) { file in
                            storageFileRow(file)
                        }
                    } label: {
                        Label(
                            "\(group.files.count) identical files · \(Theme.byteCount(group.files.first?.byteCount)) each",
                            systemImage: "doc.on.doc")
                    }
                }
            } else {
                Text("No duplicate package digests were confirmed in the scanned files.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var cleanupSection: some View {
        Section("Unreferenced files & safe cleanup") {
            if let snapshot = manager.snapshot {
                let orphans = snapshot.files.filter { $0.role == .orphaned }
                let temporaries = snapshot.files.filter { $0.role == .temporary }
                if orphans.isEmpty && temporaries.isEmpty {
                    Text("No orphan archives or abandoned import-copy artifacts were found.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(temporaries) { file in storageFileRow(file) }
                ForEach(orphans) { file in storageFileRow(file) }
            } else {
                Text("Scan storage to review file references.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func storageFileRow(_ file: LibraryManagementStore.StorageFile) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.footnote.weight(.medium)).lineLimit(1)
                    Text("\(file.role.rawValue.capitalized) · \(Theme.byteCount(file.byteCount))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if file.role == .temporary && file.cleanupEligible {
                    Button("Clean", role: .destructive) {
                        let removed = manager.cleanupTemporaryArtifact(
                            fileID: file.id, entries: libraryStore.entries)
                        notice =
                            removed
                            ? (manager.persistenceError == nil
                                ? "The abandoned temporary artifact was removed and verified absent."
                                : "The temporary artifact was removed and verified, but history finalization failed. Repair the history journal before retrying.")
                            : "Temporary cleanup failed its safety check or filesystem verification."
                        Task { await manager.refresh(entries: libraryStore.entries) }
                    }
                    .font(.caption)
                } else if file.role == .orphaned && file.packageSHA256 != nil {
                    Button("Delete…", role: .destructive) {
                        filePendingDeletion = file
                        showingDeleteConfirmation = true
                    }
                    .font(.caption)
                }
            }
            if let digest = file.packageSHA256 {
                Text("SHA-256 · \(String(digest.prefix(16)))…")
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
        }
    }

    private var historySection: some View {
        Section("Operation history · latest \(manager.records.count)") {
            Picker("Operation", selection: $historyFilter) {
                Text("All").tag("all")
                ForEach(LibraryManagementStore.Operation.allCases, id: \.rawValue) { operation in
                    Text(operation.rawValue.capitalized).tag(operation.rawValue)
                }
            }
            .pickerStyle(.menu)
            if visibleRecords.isEmpty {
                Text(
                    "No matching operations yet. Imports, validation, replacements, exports, removals and recovery attempts will appear here."
                )
                .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(visibleRecords) { record in
                DisclosureGroup {
                    LabeledContent("Outcome", value: record.outcome.rawValue.capitalized)
                    if let identifier = record.packageIdentifier {
                        LabeledContent("Package", value: identifier)
                    }
                    if let digest = record.packageSHA256 {
                        Text("SHA-256 · \(digest)").font(.caption2.monospaced()).textSelection(.enabled)
                    }
                    if let source = record.sourceName { LabeledContent("Source", value: source) }
                    if let destination = record.destinationName { LabeledContent("Destination", value: destination) }
                    if let provenance = record.provenanceSummary {
                        LabeledContent("Source provenance", value: provenance)
                    }
                    Text(record.detail).font(.caption).textSelection(.enabled)
                    if record.retryEligible, record.operation == .validatePackage,
                        let identifier = record.packageIdentifier
                    {
                        Button("Retry validation") {
                            Task {
                                _ = await libraryStore.validateRetainedPackage(bundleIdentifier: identifier)
                                await manager.refresh(entries: libraryStore.entries)
                            }
                        }
                    } else if record.retryEligible {
                        Text("Retry from the original Library or Downloads action after reviewing the error.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } label: {
                    HStack {
                        Image(systemName: symbol(for: record.outcome))
                            .foregroundStyle(color(for: record.outcome))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.operation.rawValue.capitalized).font(.subheadline.weight(.medium))
                            Text(
                                "\(record.timestamp.formatted(date: .abbreviated, time: .shortened)) · \(record.packageIdentifier ?? "Library")"
                            )
                            .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(record.outcome.rawValue.capitalized).font(.caption2)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func flagPills(_ flags: [LibraryManagementStore.LifecycleFlag]) -> some View {
        ForEach(flags, id: \.rawValue) { flag in
            StatusPill(text: flag.rawValue, color: color(for: flag))
        }
    }

    private func color(for flag: LibraryManagementStore.LifecycleFlag) -> Color {
        switch flag {
        case .invalid, .modifiedOrRepacked, .missingUnavailable: Theme.warning
        case .offloaded, .duplicateContent, .replacementCandidate, .updateAvailable: Theme.accent
        case .retained, .validated, .supersededArchived: Theme.success
        }
    }

    private func symbol(for outcome: LibraryManagementStore.Outcome) -> String {
        switch outcome {
        case .succeeded: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        case .skipped: "minus.circle"
        case .cancelled: "pause.circle"
        case .interrupted: "clock.badge.exclamationmark"
        }
    }

    private func color(for outcome: LibraryManagementStore.Outcome) -> Color {
        switch outcome {
        case .succeeded: Theme.success
        case .failed: Theme.warning
        case .skipped, .cancelled, .interrupted: .secondary
        }
    }
}
