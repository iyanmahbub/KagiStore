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
    @State private var showDiscovery = false
    @State private var pendingRemovals: [SourceRecord] = []
    @State private var showRemoveConfirmation = false

    private var visibleRecords: [SourceRecord] {
        guard favoritesOnly else { return sourceStore.records }
        return sourceStore.records.filter(\.isFavorite)
    }

    var body: some View {
        NavigationStack {
            List {
                if !sourceStore.downloadRefusals.isEmpty {
                    Section {
                        ForEach(sourceStore.downloadRefusals) { refusal in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(refusal.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(refusal.detail)
                                    .font(.caption)
                                    .foregroundStyle(Theme.danger)
                                Text(refusal.remedy)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button("Dismiss") {
                            sourceStore.dismissDownloadRefusals()
                        }
                    } header: {
                        Text("Not downloaded")
                    }
                }
                Section("Add a source") {
                    HStack {
                        TextField("https://example.com/feed.json", text: $newSourceURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel("Source feed URL")
                            .accessibilityHint("Enter the HTTPS or HTTP address of a compatible source feed.")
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
                        .disabled(newSourceURL.isEmpty || sourceStore.isValidatingSource)
                    }
                    Button {
                        showDiscovery = true
                    } label: {
                        Label("Discover sources on GitHub", systemImage: "magnifyingglass")
                            .font(.subheadline)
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
                                .kagiEnvironment()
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
                        Text(
                            favoritesOnly
                                ? "No favorites yet — tap the star on a source to pin it here."
                                : "No sources yet. Add a feed URL or discover sources on GitHub."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(
                            favoritesOnly ? "sources.empty.favorites" : "sources.empty.all")
                    }
                    ForEach(visibleRecords) { record in
                        SourceRow(record: record, editingSource: $editingSource) {
                            pendingRemovals = [record]
                            showRemoveConfirmation = true
                        }
                    }
                    .onMove { offsets, destination in
                        // Drag order applies to the full list; the filter
                        // only narrows what is on screen.
                        guard !favoritesOnly else { return }
                        sourceStore.moveSource(from: offsets, to: destination)
                    }
                    .onDelete { offsets in
                        pendingRemovals = offsets.compactMap { visibleRecords.indices.contains($0) ? visibleRecords[$0] : nil }
                        showRemoveConfirmation = !pendingRemovals.isEmpty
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
                        .accessibilityIdentifier("sources.close")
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
                        Button {
                            exportText = sourceStore.exportSettings()
                            showExportSheet = true
                        } label: {
                            Label("Export source settings", systemImage: "slider.horizontal.3")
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
                    .kagiEnvironment()
            }
            .sheet(isPresented: $showDiscovery) {
                SourceDiscoveryView()
                    .environmentObject(sourceStore)
                    .kagiEnvironment()
            }
            .sheet(item: $editingSource) { record in
                SourceEditorSheet(record: record) { url, name in
                    await sourceStore.updateSource(id: record.feedURL, url: url, displayName: name)
                }
                .kagiEnvironment()
            }
            .confirmationDialog(
                pendingRemovals.count == 1
                    ? "Remove \(pendingRemovals.first?.displayName ?? "source")?"
                    : "Remove \(pendingRemovals.count) sources?",
                isPresented: $showRemoveConfirmation,
                titleVisibility: .visible
            ) {
                Button("Remove", role: .destructive) {
                    for record in pendingRemovals {
                        sourceStore.removeSource(id: record.feedURL)
                    }
                    pendingRemovals = []
                }
                Button("Cancel", role: .cancel) { pendingRemovals = [] }
            } message: {
                Text("This removes the source and its cached feed from KagiStore. No app is uninstalled.")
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
                        Button(sourceStore.isImporting ? "Importing…" : "Import") {
                            let list = importText
                            Task {
                                await sourceStore.importList(list)
                                showImportSheet = false
                            }
                            importText = ""
                        }
                        .disabled(
                            importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || sourceStore.isImporting)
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
    let onRemove: () -> Void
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
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    record.isFavorite
                        ? "Remove \(record.displayName) from favorites"
                        : "Add \(record.displayName) to favorites"
                )
                .accessibilityHint("Controls whether this source appears in the favorites filter.")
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
                    Toggle(
                        isOn: Binding(
                            get: { record.showsNews },
                            set: { sourceStore.setNewsEnabled($0, id: record.feedURL) }
                        )
                    ) {
                        Label("Show source news", systemImage: "newspaper")
                    }
                    Button(role: .destructive, action: onRemove) {
                        Label("Remove source…", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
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
            if let readiness = sourceStore.sourceReadiness[record.feedURL],
                readiness.verdict != .empty
            {
                Text(readiness.summary)
                    .font(.caption2)
                    .foregroundStyle(
                        readiness.canVerifyEveryPackage ? .secondary : Theme.warning
                    )
                    .accessibilityLabel(
                        readiness.warning ?? "Every package in this source can be verified")
            }
            HStack(spacing: 4) {
                Image(systemName: originIcon)
                Text(originLabel)
                if let reference = trustedDiscoveryReference {
                    Link("Repository", destination: reference)
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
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

    private var originLabel: String {
        switch record.origin {
        case .builtIn: "Built-in source"
        case .discovered: "Discovered via \(record.discoveryProvider ?? "GitHub")"
        case .imported: "Imported source"
        case .userAdded: "Added by you"
        }
    }

    private var originIcon: String {
        record.origin == .discovered ? "sparkle.magnifyingglass" : "person.crop.circle"
    }

    private var trustedDiscoveryReference: URL? {
        guard record.origin == .discovered,
            let reference = record.discoveryReference,
            reference.scheme?.lowercased() == "https",
            reference.host?.lowercased() == "github.com",
            reference.user == nil, reference.password == nil,
            reference.query == nil,
            reference.path.split(separator: "/", omittingEmptySubsequences: true).count == 2
        else { return nil }
        return reference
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
