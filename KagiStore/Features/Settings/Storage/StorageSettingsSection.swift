// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftData
import SwiftUI

private struct SettingsStorageSnapshot: Sendable {
    let cacheMetrics: StorageMetrics
    let directoryBytes: [String: Int64]
}

private enum SettingsStorageFileSizer {
    static func directorySize(at directory: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}

/// Live measurements and safe cleanup actions for KagiStore-owned storage.
struct StorageSettingsSection: View {
    let container: AppContainer

    @Environment(\.modelContext) private var modelContext
    @Query private var catalogEntries: [StoredDiscoverApp]
    @Query private var newsEntries: [StoredRepoNews]
    @State private var responseCacheBytes = Int64(URLCache.shared.currentDiskUsage)
    @State private var cacheMetrics = StorageMetrics(cachedFileCount: 0, cacheBytes: 0)
    @State private var directoryBytes: [String: Int64] = [:]
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var showingFeedCacheConfirmation = false

    private var measuredTotal: Int64 {
        cacheMetrics.cacheBytes + responseCacheBytes + directoryBytes.values.reduce(0, +)
    }

    var body: some View {
        Section {
            LabeledContent("Disposable cache", value: Self.formatted(cacheMetrics.cacheBytes))
            LabeledContent("Imported archives", value: Self.formatted(directoryBytes["Imported archives"] ?? 0))
            LabeledContent("Signed archives", value: Self.formatted(directoryBytes["Signed archives"] ?? 0))
            LabeledContent("Tweak vault", value: Self.formatted(directoryBytes["Tweak vault"] ?? 0))
            LabeledContent("Virtual containers", value: Self.formatted(directoryBytes["Virtual containers"] ?? 0))
            LabeledContent("Measured total", value: Self.formatted(measuredTotal))
            Button {
                Task { await refreshStorage() }
            } label: {
                Label(isWorking ? "Measuring…" : "Refresh storage breakdown", systemImage: "arrow.clockwise")
            }
            .disabled(isWorking)
        } header: { Text("Storage Breakdown") }
        .id("storage.breakdown")
        .task { await refreshStorage() }

        Section {
            Button(role: .destructive) {
                Task { await clearCache() }
            } label: {
                Label("Clear disposable cache", systemImage: "trash")
            }
            .disabled(isWorking || cacheMetrics.cachedFileCount == 0)
            Button {
                Task { await cleanTemporaryWorkspace() }
            } label: {
                Label("Clean aged temporary files", systemImage: "clock.badge.checkmark")
            }
            .disabled(isWorking)
            NavigationLink {
                FilesView(container: container)
            } label: {
                Label("Manage files and transfers", systemImage: "folder")
            }
            Text(
                "Cache clearing leaves Library archives, certificate records, backups, "
                    + "and active pairing files untouched."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Cleanup & File Management") }
        .id("storage.cleanup")

        Section {
            LabeledContent("Cached response data", value: Self.formatted(responseCacheBytes))
            Button(role: .destructive) {
                URLCache.shared.removeAllCachedResponses()
                responseCacheBytes = Int64(URLCache.shared.currentDiskUsage)
                statusMessage = "The shared HTTP response cache was cleared."
            } label: {
                Label("Clear HTTP response cache", systemImage: "trash")
            }
        } header: { Text("HTTP Response Cache") }
        .id("storage.image-cache")

        Section {
            LabeledContent("Cached app records", value: "\(catalogEntries.count)")
            LabeledContent("Cached news records", value: "\(newsEntries.count)")
            Button(role: .destructive) { showingFeedCacheConfirmation = true } label: {
                Label("Clear repository feed cache", systemImage: "antenna.radiowaves.left.and.right")
            }
            Text("Configured sources remain saved; refresh them to rebuild their app and news cache.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Repository Feed Cache") }
        .id("storage.feed-cache")
        .confirmationDialog(
            "Clear cached repository apps and news?",
            isPresented: $showingFeedCacheConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Feed Cache", role: .destructive, action: clearRepositoryFeedCache)
            Button("Cancel", role: .cancel) {}
        }

        .alert("Storage", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    @MainActor
    private func clearRepositoryFeedCache() {
        for app in catalogEntries { modelContext.delete(app) }
        for story in newsEntries { modelContext.delete(story) }
        do {
            try modelContext.save()
            statusMessage = "Cached repository apps and news were removed. Configured sources remain."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func refreshStorage() async {
        guard !isWorking else { return }
        isWorking = true
        responseCacheBytes = Int64(URLCache.shared.currentDiskUsage)
        defer { isWorking = false }
        let directories = storageDirectories
        let snapshot = await Task.detached(priority: .utility) {
            Self.measure(directories: directories)
        }.value
        apply(snapshot)
    }

    @MainActor
    private func clearCache() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        let message = await Task.detached(priority: .utility) {
            do {
                try StorageCleaner.clearCache()
                return "Disposable cache cleared. Library archives and vault contents were kept."
            } catch {
                return error.localizedDescription
            }
        }.value
        statusMessage = message
        apply(await measureStorageDirectories())
    }

    @MainActor
    private func cleanTemporaryWorkspace() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        let report = await Task.detached(priority: .utility) {
            WorkspaceCleaner().cleanTemporaryWorkspace()
        }.value
        statusMessage = "\(report.summary) Older-than-six-hours KagiStore scratch files only."
        apply(await measureStorageDirectories())
    }

    @MainActor
    private func measureStorageDirectories() async -> SettingsStorageSnapshot {
        let directories = storageDirectories
        return await Task.detached(priority: .utility) {
            Self.measure(directories: directories)
        }.value
    }

    private var storageDirectories: [(String, URL)] {
        [
            ("Imported archives", container.importedArchivesDirectory),
            ("Signed archives", container.signedArchivesDirectory),
            ("Tweak vault", container.tweakVaultDirectory),
            ("Virtual containers", container.virtualSandboxDirectory)
        ]
    }

    @MainActor
    private func apply(_ snapshot: SettingsStorageSnapshot) {
        cacheMetrics = snapshot.cacheMetrics
        directoryBytes = snapshot.directoryBytes
    }

    private nonisolated static func measure(directories: [(String, URL)]) -> SettingsStorageSnapshot {
        let metrics = (try? StorageCleaner.metrics()) ?? StorageMetrics(cachedFileCount: 0, cacheBytes: 0)
        let sizes = Dictionary(uniqueKeysWithValues: directories.map { name, url in
            (name, SettingsStorageFileSizer.directorySize(at: url))
        })
        return SettingsStorageSnapshot(cacheMetrics: metrics, directoryBytes: sizes)
    }

    private static func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
