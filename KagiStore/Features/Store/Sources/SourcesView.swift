//
//  SourcesView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Source management: add, reorder, disable, import, and export feeds.
struct SourcesView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var newSourceURL = ""
    @State private var showImportSheet = false
    @State private var importText = ""
    @State private var exportText: String?
    @State private var showExportSheet = false
    @State private var favoritesOnly = false
    @State private var showScanner = false
    @State private var scannerDenied = false
    @State private var showDirectInstall = false
    @State private var editingSource: SourceRecord?

    private var visibleRecords: [SourceRecord] {
        guard favoritesOnly else { return sourceStore.records }
        return sourceStore.records.filter(\.isFavorite)
    }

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
                                    url.scheme == "https" || url.scheme == "http"
                                {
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
                    Button {
                        showDirectInstall = true
                    } label: {
                        Label("Install from a repository link", systemImage: "arrow.down.circle")
                            .font(.subheadline)
                    }
                }

                if sourceStore.catalog.sources.contains(where: { !$0.news.isEmpty }) {
                    Section {
                        NavigationLink {
                            AnyView(SourceNewsView())
                        } label: {
                            Label("Source news", systemImage: "newspaper")
                        }
                    }
                }

                if let error = sourceStore.persistenceError {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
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
                    if visibleRecords.isEmpty {
                        Text("No favorites yet — tap the star on a source to pin it here.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(visibleRecords) { record in
                        SourceRow(record: record, editingSource: $editingSource)
                    }
                    .onMove { offsets, destination in
                        // Drag order applies to the full list; the filter
                        // only narrows what is on screen.
                        guard !favoritesOnly else { return }
                        sourceStore.moveSource(from: offsets, to: destination)
                    }
                    .onDelete { offsets in
                        for offset in offsets where visibleRecords.indices.contains(offset) {
                            sourceStore.removeSource(id: visibleRecords[offset].feedURL)
                        }
                    }
                } header: {
                    HStack {
                        Text("Your sources")
                        Spacer()
                        if sourceStore.isRefreshing || !sourceStore.refreshingSourceIDs.isEmpty {
                            ProgressView()
                                .accessibilityLabel("Refreshing repositories")
                        }
                    }
                } footer: {
                    Text("\(sourceStore.catalog.appCount) apps across \(sourceStore.records.filter(\.isEnabled).count) enabled sources.")
                }
            }
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear(perform: openPendingSource)
            .onChange(of: environment.pendingSourceDetail) { _, value in
                guard value != nil else { return }
                openPendingSource()
            }
            .onChange(of: sourceStore.recordsRevision) { _, _ in
                openPendingSource()
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        scannerDenied = false
                        showScanner = true
                    } label: {
                        Label("Scan QR", systemImage: "qrcode.viewfinder")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            Task { await sourceStore.refreshAll() }
                        } label: {
                            Label(
                                sourceStore.isRefreshing ? "Refreshing repositories…" : "Refresh all repositories",
                                systemImage: "arrow.clockwise")
                        }
                        .disabled(
                            sourceStore.isRefreshing
                                || !sourceStore.records.contains(where: \.isEnabled))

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
                        Toggle(isOn: $favoritesOnly) {
                            Label("Favorites only", systemImage: "star")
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
            .sheet(isPresented: $showScanner) {
                scannerSheet
            }
            .sheet(isPresented: $showDirectInstall) {
                GitHubInstallSheet()
            }
            .sheet(item: $editingSource) { record in
                SourceEditorSheet(record: record) { url, name in
                    await sourceStore.updateSource(id: record.feedURL, url: url, displayName: name)
                }
            }
        }
    }

    private func openPendingSource() {
        guard let url = environment.pendingSourceDetail else { return }
        Task { @MainActor in
            await Task.yield()
            guard environment.pendingSourceDetail == url else { return }
            editingSource = sourceStore.records.first { $0.feedURL == url }
            environment.pendingSourceDetail = nil
        }
    }

    private var scannerSheet: some View {
        NavigationStack {
            ZStack {
                if scannerDenied {
                    VStack(spacing: 12) {
                        Image(systemName: "camera.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("Camera access is needed to scan source QR codes.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                } else {
                    QRScannerView(
                        onScanned: { value in
                            showScanner = false
                            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let url = URL(string: trimmed),
                                url.scheme == "https" || url.scheme == "http"
                            {
                                Task { await sourceStore.addSource(url: url) }
                            } else {
                                sourceStore.importError =
                                    "The scanned code does not contain a source URL."
                            }
                        },
                        onDenied: { scannerDenied = true }
                    )
                    .ignoresSafeArea()
                }
            }
            .navigationTitle("Scan source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { showScanner = false }
                }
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
    @Binding var editingSource: SourceRecord?
    @EnvironmentObject private var sourceStore: SourceStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle(
                    isOn: Binding(
                        get: { record.isEnabled },
                        set: { sourceStore.setEnabled($0, id: record.feedURL) }
                    )
                ) {
                    Text(record.displayName)
                        .font(.subheadline.weight(.medium))
                }
                .labelsHidden()
                Text(record.displayName)
                    .font(.subheadline.weight(.medium))
                if record.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(Theme.accent)
                }
                Spacer()
                Button {
                    sourceStore.toggleFavorite(id: record.feedURL)
                } label: {
                    Image(systemName: record.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(record.isFavorite ? Theme.accent : .secondary)
                }
                .buttonStyle(.plain)
                Menu {
                    Button {
                        editingSource = record
                    } label: {
                        Label("Edit source", systemImage: "pencil")
                    }
                    Button {
                        Task { await sourceStore.refreshSource(id: record.feedURL) }
                    } label: {
                        Label("Refresh source", systemImage: "arrow.clockwise")
                    }
                    .disabled(!record.isEnabled || sourceStore.refreshingSourceIDs.contains(record.feedURL))
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Actions for \(record.displayName)")
                if sourceStore.refreshingSourceIDs.contains(record.feedURL) {
                    ProgressView()
                }
            }
            Text(record.feedURL.host ?? record.feedURL.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            // One line when there is room (iPhone sheet); stacked
            // when the row lives in a narrow iPad sidebar column.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    provenanceStamps
                    errorMark
                }
                VStack(alignment: .leading, spacing: 4) {
                    provenanceStamps
                    errorMark
                }
            }
            if let change = record.lastChange {
                Text(changeSummary(change))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button {
                editingSource = record
            } label: {
                Label("Edit source", systemImage: "pencil")
            }
            Button {
                Task { await sourceStore.refreshSource(id: record.feedURL) }
            } label: {
                Label("Refresh source", systemImage: "arrow.clockwise")
            }
            .disabled(!record.isEnabled || sourceStore.refreshingSourceIDs.contains(record.feedURL))
        }
    }

    @ViewBuilder
    private var provenanceStamps: some View {
        if let refreshed = record.lastRefreshed {
            Text("Updated \(Theme.shortDate(refreshed))")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        if let checked = record.lastChecked,
            checked != record.lastRefreshed
        {
            Text("Checked \(Theme.shortDate(checked))")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private var errorMark: some View {
        if let error = record.lastError {
            StatusPill(
                text: record.failureStreak > 1
                    ? "\(record.failureStreak)× failed"
                    : "refresh failed",
                color: Theme.danger)
            Text(error)
                .font(.caption2)
                .foregroundStyle(Theme.danger)
                .lineLimit(2)
        }
    }

    /// One line of version-delta evidence for the last successful check.
    private func changeSummary(_ change: SourceChangeSummary) -> String {
        if change.isNoChange { return "No changes since last check" }
        var parts: [String] = []
        if change.addedApps > 0 { parts.append("+\(change.addedApps) added") }
        if change.updatedApps > 0 { parts.append("\(change.updatedApps) updated") }
        if change.removedApps > 0 { parts.append("-\(change.removedApps) removed") }
        return parts.joined(separator: " · ")
    }
}
