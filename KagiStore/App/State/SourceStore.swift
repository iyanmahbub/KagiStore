//
//  SourceStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

struct ValidatedSourceCandidate: Sendable {
    let feedURL: URL
    let source: AppSource
    let validatedAt: Date
}

/// Owns the user's source list and the merged catalog.
///
/// Persistence is a small JSON file next to the configuration; fetching
/// goes through `SourceClient`, which handles caching and conditional
/// requests. The published `catalog` is what the Store tab renders.
@MainActor
final class SourceStore: ObservableObject {
    @Published private(set) var records: [SourceRecord] = []
    @Published private(set) var catalog = SourceCatalog(sources: [])
    /// What each accepted source can verify, rebuilt with the catalog.
    @Published private(set) var sourceReadiness: [URL: SourceReadiness] = [:]
    @Published private(set) var catalogRevision: UInt64 = 0
    @Published private(set) var recordsRevision: UInt64 = 0
    @Published private(set) var isRefreshing = false
    @Published private(set) var isValidatingSource = false
    @Published private(set) var isImporting = false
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
            records = Self.orderedRecords(decoded)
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
                guard let entry = client.cachedFeed(for: record.feedURL),
                    let source = try? parser.parse(entry.body, feedURL: record.feedURL)
                else { return nil }
                guard !record.showsNews else { return source }
                return AppSource(
                    id: source.id,
                    name: source.name,
                    identifier: source.identifier,
                    sourceDescription: source.sourceDescription,
                    iconURL: source.iconURL,
                    apps: source.apps,
                    news: [])
            }
            return await SourceCatalogBuilder.shared.build(sources: sources)
        }.value
        guard generation == catalogBuildGeneration else { return }
        catalog = updatedCatalog
        sourceReadiness = SourceReadiness.evaluateAll(updatedCatalog.sources)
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
        let restored = Self.orderedRecords(decoded)
        guard restored.count <= SourceListCodec.maximumEntries else {
            throw StoreError.preconditionFailed(
                "A source backup can contain at most \(SourceListCodec.maximumEntries) records.")
        }
        var identities = Set<String>()
        for record in restored {
            guard
                let identity = try? SourceURLIdentity.identity(
                    for: record.feedURL, requireHTTPS: false),
                identities.insert(identity).inserted
            else {
                throw StoreError.preconditionFailed(
                    "The source backup contains an unsafe or duplicate feed identity.")
            }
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
        // The official feed is the one source this build knows about before the
        // user has added anything. It is recorded as a built-in so the row can
        // say where it came from, and it stays removable like every other row.
        RecommendedSources.seeds(excluding: []).enumerated().map { index, source in
            SourceRecord(
                feedURL: source.feedURL,
                displayName: source.name,
                hasCustomDisplayName: true,
                sortOrder: index,
                isFavorite: true,
                origin: .builtIn)
        }
    }

    /// Applies one deterministic order everywhere source records are restored.
    /// Favorites retain their pinning priority, explicit order remains primary,
    /// and URL identity breaks legacy/equal-order ties so catalog precedence
    /// cannot change between launches.
    private static func orderedRecords(_ records: [SourceRecord]) -> [SourceRecord] {
        records.sorted { lhs, rhs in
            if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.feedURL.absoluteString.localizedStandardCompare(rhs.feedURL.absoluteString)
                == .orderedAscending
        }
    }

    // MARK: - List management

    func searchDiscoveredSources(_ query: String) async throws -> [SourceDiscoveryCandidate] {
        try await client.searchGitHubRepositories(query: query)
    }

    func containsSource(_ url: URL) -> Bool {
        guard let identity = try? SourceURLIdentity.identity(for: url, requireHTTPS: false) else {
            return true
        }
        return records.contains {
            (try? SourceURLIdentity.identity(for: $0.feedURL, requireHTTPS: false)) == identity
        }
    }

    /// Fetches and parses a source without adding a persisted SourceRecord.
    /// The response is still untrusted; only a bounded, installable feed is accepted.
    func validateSource(url: URL) async throws -> ValidatedSourceCandidate {
        guard !isValidatingSource else {
            throw SourceDiscoveryError.validationInProgress
        }
        isValidatingSource = true
        defer { isValidatingSource = false }

        // A person pastes a repository's website far more often than its JSON
        // document, so the URL is a starting point rather than the answer. The
        // page's own `<link rel="alternate">` comes first when there is one, then
        // the document at the address given, then the well-known paths.
        var candidates: [URL] = []
        if let advertised = await advertisedFeedURL(on: url) {
            candidates.append(advertised)
        }
        candidates.append(contentsOf: SourceEndpointResolver.candidates(for: url))

        var lastError: Error = SourceDiscoveryError.invalidFeedURL
        var tried: Set<String> = []
        for candidate in candidates {
            guard
                let feedURL = try? SourceURLIdentity.canonicalFeedURL(
                    candidate, requireHTTPS: true),
                tried.insert(feedURL.absoluteString).inserted
            else { continue }
            do {
                let result = try await client.fetchWithStatus(
                    SourceRecord(feedURL: feedURL), allowCacheFallback: false)
                guard !result.usedCachedFallback else {
                    throw SourceDiscoveryError.freshValidationRequired
                }
                try Self.validateCompatibleFeed(result.source)
                return ValidatedSourceCandidate(
                    feedURL: feedURL, source: result.source, validatedAt: Date())
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// The feed a page advertises for itself, when the URL looks like a site.
    ///
    /// Fetched through the SSRF-protected client, bounded to 512 KiB, and
    /// interpreted only for a link on the same host: a page may name its own
    /// feed, but it may not move the user's source list to another server.
    private func advertisedFeedURL(on url: URL) async -> URL? {
        guard SourceEndpointResolver.isSiteRoot(url) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 10
        guard
            let fetched = try? await Self.htmlProbe.data(
                for: request, maximumSize: 512 * 1024),
            (200..<300).contains(fetched.1.statusCode),
            let html = String(data: fetched.0, encoding: .utf8)
        else { return nil }
        return SourceEndpointResolver.alternateFeedURL(inHTML: html, baseURL: url)
    }

    /// One client for the HTML probe; the feed fetches keep using `SourceClient`.
    private static let htmlProbe = SSRFProtectedHTTPClient(timeout: .seconds(10))

    @discardableResult
    func addValidatedSource(
        _ validation: ValidatedSourceCandidate,
        origin: SourceRecord.Origin = .discovered,
        discoveryProvider: String? = nil,
        discoveryReference: URL? = nil
    ) async -> Bool {
        let validationAge = Date().timeIntervalSince(validation.validatedAt)
        guard validationAge >= 0, validationAge <= 15 * 60,
            let canonical = try? SourceURLIdentity.canonicalFeedURL(
                validation.feedURL, requireHTTPS: true),
            canonical == validation.feedURL,
            validation.source.id == validation.feedURL
        else {
            importError = "This source validation is stale or does not match its feed URL. Validate it again."
            return false
        }
        guard
            let identity = try? SourceURLIdentity.identity(
                for: validation.feedURL, requireHTTPS: false),
            !records.contains(where: {
                (try? SourceURLIdentity.identity(for: $0.feedURL, requireHTTPS: false)) == identity
            })
        else {
            importError = "That source is already in your list."
            return false
        }
        do {
            try Self.validateCompatibleFeed(validation.source)
        } catch {
            importError = Self.validationMessage(for: error)
            return false
        }
        importError = nil
        let now = validation.validatedAt
        records.append(
            SourceRecord(
                feedURL: validation.feedURL,
                displayName: Self.safeDisplayName(
                    validation.source.name, fallback: validation.feedURL.host ?? "Source"),
                hasCustomDisplayName: false,
                sortOrder: (records.map(\.sortOrder).max() ?? -1) + 1,
                lastRefreshed: now,
                lastChecked: now,
                origin: origin,
                discoveryProvider: discoveryProvider,
                discoveryReference: discoveryReference))
        save()
        await rebuildCatalogAsync()
        save()
        return true
    }

    func addSource(url: URL) async {
        guard records.count < SourceListCodec.maximumEntries else {
            importError = "You can keep at most \(SourceListCodec.maximumEntries) sources. Remove one before adding another."
            return
        }
        guard let key = try? SourceURLIdentity.identity(for: url, requireHTTPS: true) else {
            importError = "Use a public HTTPS URL without credentials, private-network hosts, or authentication query parameters."
            return
        }
        guard
            !records.contains(where: {
                (try? SourceURLIdentity.identity(for: $0.feedURL, requireHTTPS: false)) == key
            })
        else {
            importError = "That source is already in your list."
            return
        }
        do {
            let validation = try await validateSource(url: url)
            _ = await addValidatedSource(validation, origin: .userAdded)
        } catch {
            importError = Self.validationMessage(for: error)
        }
    }

    private func normalizedFeedURL(_ url: URL) -> URL {
        (try? SourceURLIdentity.canonicalFeedURL(url, requireHTTPS: false)) ?? url
    }

    private static func isValidFeedURL(_ url: URL, requireHTTPS: Bool = true) -> Bool {
        (try? SourceURLIdentity.normalizedURL(url, requireHTTPS: requireHTTPS)) != nil
    }

    private static func validateCompatibleFeed(_ source: AppSource) throws {
        guard source.apps.count <= 5_000, source.news.count <= 5_000 else {
            throw SourceDiscoveryError.malformedCatalog
        }
        guard !source.apps.isEmpty else { throw SourceDiscoveryError.incompatibleFeed }
        var installable = false
        var versionCount = 0
        var linkCount = 0
        var screenshotCount = 0
        func requirePublicHTTPS(_ url: URL?) throws {
            guard let url else { return }
            guard (try? SourceURLIdentity.normalizedURL(url, requireHTTPS: true)) != nil else {
                throw SourceDiscoveryError.incompatibleFeed
            }
        }
        try requirePublicHTTPS(source.iconURL)
        for story in source.news { try requirePublicHTTPS(story.url) }
        for app in source.apps {
            try requirePublicHTTPS(app.iconURL)
            try requirePublicHTTPS(app.websiteURL)
            guard app.screenshots.count <= 100 else { throw SourceDiscoveryError.malformedCatalog }
            screenshotCount += app.screenshots.count
            guard screenshotCount <= 20_000 else { throw SourceDiscoveryError.malformedCatalog }
            for screenshot in app.screenshots { try requirePublicHTTPS(screenshot) }
            versionCount += app.versions.count
            guard versionCount <= 20_000 else { throw SourceDiscoveryError.malformedCatalog }
            for version in app.versions {
                linkCount += version.links.count
                guard linkCount <= 50_000 else { throw SourceDiscoveryError.malformedCatalog }
                for link in version.links {
                    try requirePublicHTTPS(link.url)
                    if ["ipa", "tipa"].contains(link.url.pathExtension.lowercased()) {
                        installable = true
                    }
                }
            }
        }
        guard installable else { throw SourceDiscoveryError.noInstallablePackages }
    }

    private static func safeDisplayName(_ rawValue: String, fallback: String) -> String {
        let safeScalars = rawValue.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }
        let cleaned = String(String.UnicodeScalarView(safeScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : String(cleaned.prefix(120))
    }

    private static func validationMessage(for error: Error) -> String {
        if let error = error as? LocalizedError {
            let description = error.errorDescription ?? "Source validation failed."
            if let recovery = error.recoverySuggestion { return "\(description) \(recovery)" }
            return description
        }
        return "The source could not be validated. Check the URL and feed, then try again."
    }

    /// Edits a source URL or its user-facing name without losing enablement,
    /// pinning, or sort order. URL changes discard only that URL's stale cache.
    @discardableResult
    func updateSource(id: URL, url: URL, displayName: String) async -> Bool {
        guard let index = records.firstIndex(where: { $0.feedURL == id }) else { return false }
        let feedURL = normalizedFeedURL(url)
        guard Self.isValidFeedURL(feedURL, requireHTTPS: feedURL != id) else {
            importError = "Use a safe public HTTPS source URL without credentials or local-network hosts."
            return false
        }
        let oldRecord = records[index]
        let oldIdentity = try? SourceURLIdentity.identity(for: oldRecord.feedURL, requireHTTPS: false)
        let newIdentity = try? SourceURLIdentity.identity(for: feedURL, requireHTTPS: false)
        guard let newIdentity,
            newIdentity == oldIdentity
                || !records.contains(where: {
                    $0.feedURL != id
                        && (try? SourceURLIdentity.identity(for: $0.feedURL, requireHTTPS: false)) == newIdentity
                })
        else {
            importError = "That source is already in your list."
            return false
        }

        let validation: ValidatedSourceCandidate?
        if feedURL == id {
            validation = nil
        } else {
            do {
                validation = try await validateSource(url: feedURL)
            } catch {
                importError = Self.validationMessage(for: error)
                return false
            }
        }
        importError = nil
        let cleanedName = Self.safeDisplayName(displayName, fallback: "")
        let customName = cleanedName.isEmpty ? nil : cleanedName
        let validatedAt = validation?.validatedAt
        let validatedName = validation.map {
            Self.safeDisplayName($0.source.name, fallback: feedURL.host ?? "Source")
        }
        records[index] = SourceRecord(
            feedURL: feedURL,
            displayName: customName ?? validatedName ?? (feedURL.host ?? feedURL.absoluteString),
            hasCustomDisplayName: customName != nil,
            isEnabled: oldRecord.isEnabled,
            sortOrder: oldRecord.sortOrder,
            lastRefreshed: validatedAt ?? oldRecord.lastRefreshed,
            lastChecked: validatedAt ?? oldRecord.lastChecked,
            lastError: validation == nil ? oldRecord.lastError : nil,
            failureStreak: validation == nil ? oldRecord.failureStreak : 0,
            lastChange: validation == nil ? oldRecord.lastChange : nil,
            isFavorite: oldRecord.isFavorite,
            showsNews: oldRecord.showsNews,
            origin: validation == nil ? oldRecord.origin : .userAdded,
            discoveryProvider: validation == nil ? oldRecord.discoveryProvider : nil,
            discoveryReference: validation == nil ? oldRecord.discoveryReference : nil)
        if feedURL != id {
            client.clearCache(for: id)
            lastRefreshErrors.removeValue(forKey: id.absoluteString)
        }
        save()
        await rebuildCatalogAsync()
        save()
        return true
    }

    /// Freshness as the feed adapter measured it, never as the request's success implied.
    @Published private(set) var lastFeedResponses: [URL: SourceFeedResponse] = [:]

    /// A download that never started, with the reason and the way forward.
    ///
    /// These belong to the source surface rather than the queue: the row in the
    /// Library says what stopped, and this says which source caused it and what
    /// that source has to do about it.
    struct DownloadRefusal: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let detail: String
        let remedy: String
        let recordedAt = Date()
    }

    /// Newest first, capped so a repeatedly tapped row cannot grow unbounded.
    @Published private(set) var downloadRefusals: [DownloadRefusal] = []

    /// Records a refusal the user can act on, dropping the oldest beyond five.
    func noteDownloadRefusal(title: String, refusal: DownloadIntegrityPolicy.Refusal) {
        downloadRefusals.insert(
            DownloadRefusal(title: title, detail: refusal.detail, remedy: refusal.remedy),
            at: 0)
        if downloadRefusals.count > 5 {
            downloadRefusals.removeLast(downloadRefusals.count - 5)
        }
    }

    func dismissDownloadRefusals() {
        downloadRefusals.removeAll()
    }

    /// Refreshes one source through the feed adapter.
    ///
    /// The adapter wraps `SourceClient`, so conditional requests, the on-disk cache and
    /// per-URL coalescing are unchanged; what it adds is a bounded body and a response that
    /// states whether anything new arrived. A failed adapter refresh falls through to the
    /// existing path rather than leaving the catalog stale.
    @discardableResult
    func refreshThroughFeedAdapter(id: URL) async -> SourceFeedResponse? {
        guard let record = records.first(where: { $0.feedURL == id }), record.isEnabled else {
            return nil
        }
        let adapter = SourceClientFeedAdapter(client: client, record: record)
        do {
            let response = try await adapter.refresh(entityTag: lastFeedResponses[id]?.entityTag)
            lastFeedResponses[id] = response
            await rebuildCatalogAsync()
            save()
            return response
        } catch {
            lastRefreshErrors[id.absoluteString] = error.localizedDescription
            return nil
        }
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

    /// Toggles only this feed's stories; its apps remain in the merged catalog.
    func setNewsEnabled(_ enabled: Bool, id: URL) {
        guard let index = records.firstIndex(where: { $0.feedURL == id }) else { return }
        records[index].showsNews = enabled
        rebuildCatalog()
        save()
    }

    func rename(id: URL, to name: String) {
        guard let index = records.firstIndex(where: { $0.feedURL == id }) else { return }
        let cleaned = Self.safeDisplayName(name, fallback: "")
        records[index].displayName =
            cleaned.isEmpty
            ? (records[index].feedURL.host ?? records[index].feedURL.absoluteString)
            : cleaned
        records[index].hasCustomDisplayName = !cleaned.isEmpty
        save()
    }

    // MARK: - Import / export

    func importList(_ text: String) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            let format = SourceListCodec.detectFormat(text)
            let result = try SourceListCodec.importList(text, format: format)
            var added = 0
            var duplicates = 0
            var invalid = result.rejected.count
            var limitReached = false
            for rawURL in result.urls {
                guard let identity = try? SourceURLIdentity.identity(for: rawURL, requireHTTPS: false) else {
                    invalid += 1
                    continue
                }
                if let existingIndex = records.firstIndex(where: {
                    (try? SourceURLIdentity.identity(for: $0.feedURL, requireHTTPS: false)) == identity
                }) {
                    duplicates += 1
                    if let importedSettings = result.settingsByURL.first(where: {
                        (try? SourceURLIdentity.identity(for: $0.key, requireHTTPS: false)) == identity
                    })?.value {
                        if let displayName = importedSettings.displayName {
                            records[existingIndex].displayName = displayName
                        }
                        records[existingIndex].hasCustomDisplayName = importedSettings.displayName != nil
                        records[existingIndex].isEnabled = importedSettings.isEnabled
                        records[existingIndex].isFavorite = importedSettings.isFavorite
                        records[existingIndex].showsNews = importedSettings.showsNews
                        records[existingIndex].sortOrder = importedSettings.sortOrder
                    }
                    continue
                }
                if records.count >= SourceListCodec.maximumEntries {
                    limitReached = true
                    break
                }
                do {
                    let validation = try await validateSource(url: rawURL)
                    if await addValidatedSource(validation, origin: .imported) {
                        added += 1
                        let validatedIdentity = try? SourceURLIdentity.identity(
                            for: validation.feedURL, requireHTTPS: false)
                        if let importedSettings = result.settingsByURL.first(where: {
                            (try? SourceURLIdentity.identity(for: $0.key, requireHTTPS: false))
                                == validatedIdentity
                        })?.value,
                            let index = records.firstIndex(where: {
                                $0.feedURL == validation.feedURL
                            })
                        {
                            records[index].displayName =
                                importedSettings.displayName
                                ?? Self.safeDisplayName(
                                    validation.source.name,
                                    fallback: validation.feedURL.host ?? "Source")
                            records[index].hasCustomDisplayName = importedSettings.displayName != nil
                            records[index].isEnabled = importedSettings.isEnabled
                            records[index].isFavorite = importedSettings.isFavorite
                            records[index].showsNews = importedSettings.showsNews
                            records[index].sortOrder = importedSettings.sortOrder
                        }
                    } else {
                        duplicates += 1
                    }
                } catch {
                    invalid += 1
                }
            }
            if !result.settingsByURL.isEmpty {
                records = Self.orderedRecords(records)
                for (position, _) in records.enumerated() {
                    records[position].sortOrder = position
                }
                await rebuildCatalogAsync()
                save()
            }
            let rejectedCount = invalid + duplicates
            importError =
                limitReached
                ? "Added \(added) source(s). The \(SourceListCodec.maximumEntries)-source limit was reached; the remaining entries were not imported."
                : (rejectedCount > 0
                    ? "Added \(added) validated source(s); skipped \(invalid) invalid or incompatible and \(duplicates) duplicate entries."
                    : nil)
            log.info("sources", "Imported \(added) validated sources (\(rejectedCount) rejected or duplicate)")
        } catch let failure as SourceListCodec.ListError {
            switch failure {
            case .emptyDocument:
                importError = "The list is empty."
            case .noValidEntries:
                importError = "No valid source URLs were found."
            case .undecodableJSON(let detail):
                importError = "Could not read the list: \(detail)"
            case .documentTooLarge:
                importError = "The source list is too large to import."
            case .tooManyEntries:
                importError = "A source list can contain at most \(SourceListCodec.maximumEntries) entries."
            }
        } catch {
            importError = error.localizedDescription
        }
    }

    func exportList(format: SourceListCodec.Format) -> String? {
        let urls = records.filter(\.isEnabled).map(\.feedURL)
        return try? SourceListCodec.exportList(urls, format: format)
    }

    /// Portable migration export retains disabled sources, favorites and order.
    func exportSettings() -> String? {
        try? SourceListCodec.exportSettings(records)
    }

    // MARK: - Refresh

    func refreshAll() async {
        await refresh(records: records.filter(\.isEnabled))
    }

    /// Refreshes only sources due under the user's persisted policy. This is
    /// called when the app enters the foreground; it does not promise an iOS
    /// background refresh opportunity.
    func hasDueSources(
        policy: StoreConfiguration.RefreshPolicy,
        now: Date = Date()
    ) -> Bool {
        records.contains { record in
            record.isEnabled
                && SourceRefreshSchedule.isDue(
                    policy: policy, lastChecked: record.lastChecked, now: now)
        }
    }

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
        guard !Task.isCancelled else { return }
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
            guard !Task.isCancelled else { return }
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
                if !records[index].hasCustomDisplayName {
                    records[index].displayName = Self.safeDisplayName(
                        source.name, fallback: record.feedURL.host ?? "Source")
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
            guard !Task.isCancelled else { return }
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
