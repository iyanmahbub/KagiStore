// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

/// Queue filters for the Downloads console.
public enum DownloadsFeature {
    public enum Filter: String, CaseIterable, Identifiable {
        case active, finished

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .active: "Active & Signing"
            case .finished: "Completed & Failed"
            }
        }
    }
}

/// Background transfer queue, signing timeline, and Wi-Fi-deferred package controls.
struct DownloadsView: View {
    let container: AppContainer

    @AppStorage("discover.deferredWiFiPackages.v1") private var deferredStorage = ""
    @AppStorage("downloads.maxConcurrent") private var maxConcurrentDownloads = 2
    @State private var filter: DownloadsFeature.Filter = .active
    @State private var cellularMonitor = CellularDownloadMonitor()
    @State private var showingDirectURLSheet = false
    @State private var showingAppStoreHistoryLookup = false
    @State private var directURLText = ""
    @State private var statusMessage: String?
    @State private var isCleaningSpace = false

    private var deferredPackages: [AppPackage] {
        guard let data = Data(base64Encoded: deferredStorage),
              let packages = try? JSONDecoder().decode([AppPackage].self, from: data) else {
            return []
        }
        return packages
    }

    private var deferredQueueItems: [ManagedDownload] {
        container.downloads.downloads.filter { $0.status == .wifiDeferred }
    }

    private var activeDownloads: [ManagedDownload] {
        container.downloads.downloads.filter {
            [.queued, .downloading, .paused].contains($0.status)
        }
    }

    private var completedDownloads: [ManagedDownload] {
        container.downloads.downloads.filter {
            $0.status == .completed || $0.status == .failed
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Queue", selection: $filter) {
                    ForEach(DownloadsFeature.Filter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                Stepper("Concurrent transfers: \(maxConcurrentDownloads)",
                        value: $maxConcurrentDownloads, in: 1...3)
                    .onChange(of: maxConcurrentDownloads) { _, value in
                        container.downloads.setMaximumConcurrentDownloads(value)
                    }
            }

            if filter == .active {
                activeSection
                wifiDeferredSection
            } else {
                finishedSection
            }
            Section {
                Button {
                    freeUpDownloadWorkspace()
                } label: {
                    Label(isCleaningSpace ? "Cleaning…" : "Free Up Space", systemImage: "sparkles")
                }
                .disabled(isCleaningSpace || !FreeSpaceCleanupPolicy.mayRun(
                    activeSigningOperationCount: container.activeSigningOperations
                        + container.downloads.downloads.filter { $0.status == .signingOnly }.count
                ))
                Text("Removes aged KagiStore temporary workspaces. Downloads and signing jobs are kept safe.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } header: { Text("Storage") }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
        .navigationTitle("Downloads")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAppStoreHistoryLookup = true
                } label: {
                    Label("App Store Versions", systemImage: "bag.badge.plus")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingDirectURLSheet = true
                } label: {
                    Label("Add direct URL", systemImage: "plus")
                }
                .accessibilityHint("Queue one or more HTTPS archive URLs.")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    container.downloads.resumeInterruptedDownloads()
                } label: {
                    Label("Resume queue", systemImage: "play.circle")
                }
                .disabled(!activeDownloads.contains(where: { $0.status == .queued }))
            }
        }
        .task {
            container.downloads.setMaximumConcurrentDownloads(maxConcurrentDownloads)
            cellularMonitor.start()
            if cellularMonitor.isUsingWiFi { enqueueDeferredPackages() }
        }
        .onChange(of: cellularMonitor.isUsingWiFi) { _, isUsingWiFi in
            if isUsingWiFi { enqueueDeferredPackages() }
        }
        .sheet(isPresented: $showingAppStoreHistoryLookup) {
            AppStoreHistoryLookupSheet(downloads: container.downloads)
        }
        .sheet(isPresented: $showingDirectURLSheet) {
            directURLSheet
        }
        .alert("Downloads", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private var activeSection: some View {
        Section {
            if container.downloads.activeCount > 0 {
                ProgressView(value: container.downloads.aggregateProgress) {
                    Text("Transfer progress")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(container.signingTasks) { activity in
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(activity.name).font(.subheadline.weight(.medium))
                        Text("Signing-only task · \(activity.startedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            ForEach(activeDownloads) { download in
                DownloadRow(
                    download: download,
                    onPause: { container.downloads.pause(download.id) },
                    onResume: { container.downloads.resume(download.id) },
                    onCancel: { container.downloads.cancel(download.id) },
                    onDownloadAnyway: { container.downloads.downloadAnyway(download.id) }
                )
            }
            if container.signingTasks.isEmpty && activeDownloads.isEmpty {
                ContentUnavailableView(
                    "Queue is clear",
                    systemImage: "checkmark.circle",
                    description: Text("Downloads and signing activity will appear here.")
                )
            }
        } header: { Text("Active & Signing") }
    }

    private var wifiDeferredSection: some View {
        Section {
            if deferredPackages.isEmpty && deferredQueueItems.isEmpty {
                Text("Large packages saved for Wi-Fi appear here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(deferredPackages) { package in
                HStack(spacing: 10) {
                    packageIcon(package.iconURL)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(package.name).font(.subheadline.weight(.medium))
                        Text(packageSize(package.fileSizeBytes))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Download Anyway on Cellular") {
                        enqueue(package)
                        removeDeferred(package.id)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            }
            ForEach(deferredQueueItems) { download in
                DownloadRow(
                    download: download,
                    onPause: { },
                    onResume: { container.downloads.downloadAnyway(download.id) },
                    onCancel: { container.downloads.cancel(download.id) },
                    onDownloadAnyway: { container.downloads.downloadAnyway(download.id) }
                )
            }
        } header: { Text("Queued for Wi-Fi") }
    }

    private var finishedSection: some View {
        Section {
            if completedDownloads.isEmpty {
                ContentUnavailableView(
                    "No finished downloads",
                    systemImage: "tray",
                    description: Text("Completed and failed transfers stay here until removed.")
                )
            }
            ForEach(completedDownloads) { download in
                DownloadRow(
                    download: download,
                    onPause: { },
                    onResume: { container.downloads.retry(download.id) },
                    onCancel: { container.downloads.cancel(download.id) },
                    onDownloadAnyway: { container.downloads.retry(download.id) }
                )
            }
        } header: { Text("Completed & Failed") }
    }

    @MainActor
    private func freeUpDownloadWorkspace() {
        let signingCount = container.activeSigningOperations
            + container.downloads.downloads.filter { $0.status == .signingOnly }.count
        guard FreeSpaceCleanupPolicy.mayRun(activeSigningOperationCount: signingCount), !isCleaningSpace else {
            statusMessage = "Free Up Space is paused while a signing or install job is active."
            return
        }
        isCleaningSpace = true
        let protectedDownloads = Set(container.downloads.downloads.compactMap { download -> URL? in
            switch download.status {
            case .queued, .wifiDeferred, .signingOnly, .downloading, .paused:
                download.localURL
            case .completed, .failed:
                nil
            }
        })
        Task {
            let report = await Task.detached(priority: .utility) {
                WorkspaceCleaner().cleanTemporaryWorkspace(protecting: protectedDownloads)
            }.value
            statusMessage = "\(report.summary) Pending and active downloads were protected."
            isCleaningSpace = false
        }
    }

    private var directURLSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $directURLText)
                        .frame(minHeight: 140)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Paste HTTPS .ipa or .deb URLs per line. Use `primary | mirror` for fallback.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: { Text("Archive URLs") }
                Section {
                    Text("Signing requires a Library record and an explicit signing identity selection.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Signing")
                }
            }
            .navigationTitle("Direct URL Downloader")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingDirectURLSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Queue") { queueDirectURLs() }
                        .disabled(parsedDirectURLs.isEmpty)
                }
            }
        }
    }

    private var parsedDirectURLs: [(primary: URL, fallbacks: [URL])] {
        directURLText.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let parts = rawLine.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let first = parts.first, let primary = validatedArchiveURL(first) else { return nil }
            let fallbacks = parts.dropFirst().compactMap(validatedArchiveURL)
            guard fallbacks.count == parts.count - 1,
                  fallbacks.allSatisfy({ $0.pathExtension.lowercased() == primary.pathExtension.lowercased() }) else {
                return nil
            }
            return (primary, fallbacks)
        }
    }

    private func validatedArchiveURL(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme?.lowercased() == "https",
              ["ipa", "deb"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private func queueDirectURLs() {
        let plans = parsedDirectURLs
        guard !plans.isEmpty else { return }
        for plan in plans {
            container.downloads.enqueue(
                name: plan.primary.deletingPathExtension().lastPathComponent,
                from: plan.primary,
                fileName: plan.primary.lastPathComponent,
                fallbackURLs: plan.fallbacks
            )
        }
        directURLText = ""
        showingDirectURLSheet = false
    }

    private func enqueue(_ package: AppPackage) {
        guard let url = package.downloadURL, !url.isFileURL else { return }
        container.downloads.enqueue(
            name: package.name,
            from: url,
            iconURL: package.iconURL,
            expectedBytes: package.fileSizeBytes
        )
    }

    private func enqueueDeferredPackages() {
        guard cellularMonitor.isUsingWiFi else { return }
        let packages = deferredPackages
        guard !packages.isEmpty else { return }
        for package in packages { enqueue(package) }
        deferredStorage = ""
    }

    private func removeDeferred(_ id: UUID) {
        let remaining = deferredPackages.filter { $0.id != id }
        guard let data = try? JSONEncoder().encode(remaining) else { return }
        deferredStorage = data.base64EncodedString()
    }

    private func packageIcon(_ url: URL?) -> some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Image(systemName: "app.dashed")
                .font(.title2)
                .foregroundStyle(.secondary)
        }
        .frame(width: 42, height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func packageSize(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "Waiting for Wi-Fi" }
        return "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) · Waiting for Wi-Fi"
    }
}
