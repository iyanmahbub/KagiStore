//
//  SourceStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

/// Owns the user's source list and the merged catalog.
///
/// Persistence is a small JSON file next to the configuration; fetching
/// goes through `SourceClient`, which handles caching and conditional
/// requests. The published `catalog` is what the Store tab renders.
@MainActor
final class SourceStore: ObservableObject {
    @Published private(set) var records: [SourceRecord] = []
    @Published private(set) var catalog = SourceCatalog(sources: [])
    @Published private(set) var catalogRevision: UInt64 = 0
    @Published private(set) var recordsRevision: UInt64 = 0
    @Published private(set) var isRefreshing = false
    @Published private(set) var refreshingSourceIDs: Set<URL> = []
    @Published private(set) var lastRefreshErrors: [String: String] = [:]
    @Published private(set) var persistenceError: String?
    @Published var importError: String?

    private let client: SourceClient
    private let log: StoreLog
    private let fileURL: URL
    private var catalogBuildGeneration = 0

    init(client: SourceClient, log: StoreLog = .shared, fileURL: URL? = nil) {
        self.client = client
        self.log = log
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = AppEnvironment.workspaceDirectory
            self.fileURL = base.appendingPathComponent("sources.json")
        }
    }

    // MARK: - Persistence

    func load() async {
        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try JSONDecoder().decode([SourceRecord].self, from: data)
            records = decoded.sorted { lhs, rhs in
                if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
                return lhs.sortOrder < rhs.sortOrder
            }
            persistenceError = nil
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            records = Self.builtinRecords()
            save()
        } catch {
            // Preserve corrupt or unreadable user data. Starting with an
            // empty in-memory list is safer than replacing the only copy.
            records = Self.builtinRecords()
            persistenceError = "Saved sources could not be read. The existing file was left untouched."
            log.error("sources", "Saved source records could not be decoded or read.")
        }
        recordsRevision &+= 1
        await rebuildCatalogAsync()
    }

    /// Reads and decodes cached manifests off the main actor so the previous
    /// accepted catalog is visible before any network refresh begins.
    private func rebuildCatalogAsync() async {
        catalogBuildGeneration += 1
        let generation = catalogBuildGeneration
        let enabledRecords = records.filter(\.isEnabled)
        let client = client
        let updatedCatalog = await Task.detached(priority: .utility) {
            let parser = SourceManifestParser()
            let sources = enabledRecords.compactMap { record -> AppSource? in
                guard let entry = client.cachedFeed(for: record.feedURL) else { return nil }
                return try? parser.parse(entry.body, feedURL: record.feedURL)
            }
            return await SourceCatalogBuilder.shared.build(sources: sources)
        }.value
        guard generation == catalogBuildGeneration else { return }
        catalog = updatedCatalog
        catalogRevision &+= 1
    }

    /// Rebuilds from accepted cache entries without waiting on network I/O.
    func refreshCatalogFromCache() async {
        await rebuildCatalogAsync()
    }

    /// Encodes every record, favorites and order included, for backups.
    func backupRecordsJSON() throws -> Data {
        try JSONEncoder().encode(records)
    }

    /// Replaces the current list with the one from a backup.
    func restoreRecords(from data: Data) throws {
        let decoded = try JSONDecoder().decode([SourceRecord].self, from: data)
        let restored = decoded.sorted { lhs, rhs in
            if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
            return lhs.sortOrder < rhs.sortOrder
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded = try encoder.encode(restored)
        try AtomicFileWriter().write(encoded, to: fileURL)
        records = restored
        recordsRevision &+= 1
        persistenceError = nil
        rebuildCatalog()
    }

    func save() {
        recordsRevision &+= 1
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(records)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try AtomicFileWriter().write(data, to: fileURL)
            persistenceError = nil
        } catch {
            persistenceError =
                "Source changes are available for this session but could not be saved. Check available storage and try again."
            log.error("sources", "Source records could not be persisted.")
        }
    }

    /// First-run state: no sources. The Store tab shows an empty state that
    /// links to the sources sheet, where feeds are added explicitly.
    private static func builtinRecords() -> [SourceRecord] {
        []
    }

    // MARK: - List management

    func addSource(url: URL) async {
        let feedURL = normalizedFeedURL(url)
        guard Self.isValidFeedURL(feedURL) else {
            importError = "Enter a valid HTTP or HTTPS source URL with a host."
            return
        }
        guard !records.contains(where: { $0.feedURL == feedURL }) else {
            importError = "That source is already in your list."
            return
        }
        importError = nil
        let record = SourceRecord(
            feedURL: feedURL,
            sortOrder: (records.map(\.sortOrder).max() ?? -1) + 1)
        records.append(record)
        save()
        await refresh(record)
        await rebuildCatalogAsync()
        // Persist the provenance the refresh just recorded.
        save()
    }

    private func normalizedFeedURL(_ url: URL) -> URL {
        if url.host?.lowercased() == "github.com",
            let repository = try? GitHubRepository(url.absoluteString)
        {
            return repository.releasesAPIURL
        }
        return url
    }

    private static func isValidFeedURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
            ["http", "https"].contains(scheme),
            let host = url.host, !host.isEmpty,
            url.user == nil, url.password == nil
        else { return false }
        return true
    }

    /// Edits a source URL or its user-facing name without losing enablement,
    /// pinning, or sort order. URL changes discard only that URL's stale cache.
    @discardableResult
    func updateSource(id: URL, url: URL, displayName: String) async -> Bool {
        let feedURL = normalizedFeedURL(url)
        guard Self.isValidFeedURL(feedURL) else {
            importError = "Enter a valid HTTP or HTTPS source URL with a host."
            return false
        }
        guard let index = records.firstIndex(where: { $0.feedURL == id }) else { return false }
        guard feedURL == id || !records.contains(where: { $0.feedURL == feedURL }) else {
            importError = "That source is already in your list."
            return false
        }
        importError = nil
        let oldRecord = records[index]
        let cleanedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let customName = cleanedName.isEmpty ? nil : cleanedName
        records[index] = SourceRecord(
            feedURL: feedURL,
            displayName: customName ?? (feedURL.host ?? feedURL.absoluteString),
            hasCustomDisplayName: customName != nil,
            isEnabled: oldRecord.isEnabled,
            sortOrder: oldRecord.sortOrder,
            lastRefreshed: feedURL == id ? oldRecord.lastRefreshed : nil,
            lastChecked: feedURL == id ? oldRecord.lastChecked : nil,
            lastError: feedURL == id ? oldRecord.lastError : nil,
            failureStreak: feedURL == id ? oldRecord.failureStreak : 0,
            lastChange: feedURL == id ? oldRecord.lastChange : nil,
            isFavorite: oldRecord.isFavorite)
        if feedURL != id {
            client.clearCache(for: id)
            lastRefreshErrors.removeValue(forKey: id.absoluteString)
        }
        save()
        if records[index].isEnabled {
            await refresh(records[index])
            await rebuildCatalogAsync()
            save()
        } else {
            await rebuildCatalogAsync()
        }
        return true
    }

    func refreshSource(id: URL) async {
        guard let record = records.first(where: { $0.feedURL == id }), record.isEnabled else { return }
        await refresh(record)
        await rebuildCatalogAsync()
        save()
    }

    /// Pins or unpins a source to the top of the list, keeping the
    /// stored order consistent with what the list shows.
    func toggleFavorite(id: URL) {
        guard let index = records.firstIndex(where: { $0.feedURL == id }) else { return }
        records[index].isFavorite.toggle()
        records.sort { lhs, rhs in
            if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
            return lhs.sortOrder < rhs.sortOrder
        }
        for (position, record) in records.enumerated() {
            records[position].sortOrder = position
        }
        save()
    }

    func removeSource(id: URL) {
        records.removeAll { $0.feedURL == id }
        lastRefreshErrors.removeValue(forKey: id.absoluteString)
        client.clearCache(for: id)
        rebuildCatalog()
        save()
    }

    func moveSource(from offsets: IndexSet, to destination: Int) {
        records.move(fromOffsets: offsets, toOffset: destination)
        for (index, record) in records.enumerated() {
            records[index].sortOrder = index
        }
        rebuildCatalog()
        save()
    }

    func setEnabled(_ enabled: Bool, id: URL) {
        guard let index = records.firstIndex(where: { $0.feedURL == id }) else { return }
        records[index].isEnabled = enabled
        rebuildCatalog()
        save()
    }

    func rename(id: URL, to name: String) {
        guard let index = records.firstIndex(where: { $0.feedURL == id }) else { return }
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        records[index].displayName =
            cleaned.isEmpty
            ? (records[index].feedURL.host ?? records[index].feedURL.absoluteString)
            : cleaned
        records[index].hasCustomDisplayName = !cleaned.isEmpty
        save()
    }

    // MARK: - Import / export

    func importList(_ text: String) async {
        do {
            let format = SourceListCodec.detectFormat(text)
            let result = try SourceListCodec.importList(text, format: format)
            var added = 0
            var duplicates = 0
            for rawURL in result.urls {
                let url = normalizedFeedURL(rawURL)
                guard Self.isValidFeedURL(url) else { continue }
                guard !records.contains(where: { $0.feedURL == url }) else {
                    duplicates += 1
                    continue
                }
                records.append(SourceRecord(feedURL: url, sortOrder: records.count))
                added += 1
            }
            save()
            let rejectedCount = result.rejected.count + duplicates
            importError =
                rejectedCount > 0
                ? "Added \(added) source(s); skipped \(rejectedCount) invalid or duplicate entries."
                : nil
            log.info("sources", "Imported \(added) sources (\(rejectedCount) rejected or duplicate)")
            await refreshAll()
        } catch let failure as SourceListCodec.ListError {
            switch failure {
            case .emptyDocument:
                importError = "The list is empty."
            case .noValidEntries:
                importError = "No valid source URLs were found."
            case .undecodableJSON(let detail):
                importError = "Could not read the list: \(detail)"
            }
        } catch {
            importError = error.localizedDescription
        }
    }

    func exportList(format: SourceListCodec.Format) -> String? {
        let urls = records.filter(\.isEnabled).map(\.feedURL)
        return try? SourceListCodec.exportList(urls, format: format)
    }

    // MARK: - Refresh

    func refreshAll() async {
        await refresh(records: records.filter(\.isEnabled))
    }

    /// Refreshes only sources due under the user's persisted policy. This is
    /// called when the app enters the foreground; it does not promise an iOS
    /// background refresh opportunity.
    func refreshIfDue(
        policy: StoreConfiguration.RefreshPolicy,
        now: Date = Date()
    ) async {
        let dueRecords = records.filter { record in
            record.isEnabled
                && SourceRefreshSchedule.isDue(
                    policy: policy, lastChecked: record.lastChecked, now: now)
        }
        await refresh(records: dueRecords)
    }

    private func refresh(records recordsToRefresh: [SourceRecord]) async {
        guard !isRefreshing, !recordsToRefresh.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        await withTaskGroup(of: Void.self) { group in
            for record in recordsToRefresh {
                group.addTask { [weak self] in
                    await self?.refresh(record)
                }
            }
        }
        await rebuildCatalogAsync()
        save()
    }

    private func refresh(_ record: SourceRecord) async {
        guard refreshingSourceIDs.insert(record.feedURL).inserted else { return }
        defer { refreshingSourceIDs.remove(record.feedURL) }
        // Snapshot the previous accepted manifest before the fetch:
        // a 200 overwrites the cache, so this is the baseline the
        // delta is measured against.
        let client = client
        let previous = await Task.detached(priority: .utility) {
            client.cachedFeed(for: record.feedURL)
                .flatMap { entry in
                    try? SourceManifestParser().parse(
                        entry.body,
                        feedURL: record.feedURL)
                }
        }.value
        do {
            let fetchResult = try await client.fetchWithStatus(record)
            let source = fetchResult.source
            if fetchResult.usedCachedFallback {
                let message = "Offline; showing the last accepted cached feed."
                if let index = records.firstIndex(where: { $0.feedURL == record.feedURL }) {
                    records[index].lastChecked = Date()
                    records[index].failureStreak += 1
                    records[index].lastError = message
                }
                lastRefreshErrors[record.feedURL.absoluteString] = message
                log.notice("sources", "Offline; retained cached source \(record.feedURL.host ?? "?")")
                return
            }
            if let index = records.firstIndex(where: { $0.feedURL == record.feedURL }) {
                if !records[index].hasCustomDisplayName, !source.name.isEmpty {
                    records[index].displayName = source.name
                }
                records[index].lastRefreshed = Date()
                records[index].lastChecked = records[index].lastRefreshed
                records[index].lastError = nil
                records[index].failureStreak = 0
                // No previous manifest means no provable delta: the
                // first check only sets the baseline.
                records[index].lastChange = SourceChangeSummary.diff(
                    from: previous, to: source)
            }
            lastRefreshErrors.removeValue(forKey: record.feedURL.absoluteString)
            log.debug("sources", "Refreshed \(source.name)")
        } catch {
            let message = error.localizedDescription
            if let index = records.firstIndex(where: { $0.feedURL == record.feedURL }) {
                records[index].lastChecked = Date()
                records[index].failureStreak += 1
                // The failure never becomes the story: last good
                // refresh and delta stay as they were.
                records[index].lastError = message
            }
            lastRefreshErrors[record.feedURL.absoluteString] = message
            log.notice("sources", "Refresh failed for \(record.feedURL.host ?? "?"): \(message)")
        }
    }

    /// Rebuilds the merged catalog from the sources that are enabled and
    /// have been fetched at least once.
    func rebuildCatalog() {
        Task { await rebuildCatalogAsync() }
    }

    /// Looks up one app across the catalog.
    func app(bundleIdentifier: String) -> StoreApp? {
        catalog.entry(bundleIdentifier: bundleIdentifier)?.app
    }

    /// Which enabled sources publish a given app.
    func sources(publishing bundleIdentifier: String) -> [AppSource] {
        catalog.sources(publishing: bundleIdentifier)
    }
}
