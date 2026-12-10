// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftData

/// Shared repository refresh pipeline used by Discover and the Sources console.
///
/// A refresh replaces cached listings for one source so removed upstream packages do not
/// linger. Failures are reported per source and never delete previously cached rows,
/// keeping the storefront usable offline.
struct SourceRefreshCoordinator: Sendable {
    private struct FetchOutcome: Sendable {
        let sourceID: UUID
        let feed: ParsedSourceFeed?
        let usedMirror: Bool
        let duration: Double
        let message: String?
    }

    struct Failure: Identifiable, Sendable {
        let id: UUID
        let sourceName: String
        let reason: String
    }

    struct Outcome: Sendable {
        var refreshed: Int
        var failures: [Failure]

        var message: String? {
            guard !failures.isEmpty else { return nil }
            let list = failures.map { "\($0.sourceName): \($0.reason)" }.joined(separator: "\n")
            return "\(failures.count) source(s) could not refresh. "
                + "Previously cached listings remain available offline.\n\n\(list)"
        }
    }

    let parser: SourceFeedParser
    let session: URLSession

    init(parser: SourceFeedParser = SourceFeedParser(), session: URLSession = .shared) {
        self.parser = parser
        self.session = session
    }

    /// Downloads and caches every source, replacing that source's cached catalog and news.
    @MainActor
    func refresh(
        sources: [StoredRepoSource],
        cachedApps: [StoredDiscoverApp],
        cachedNews: [StoredRepoNews],
        context: ModelContext,
        feedKeys: [UUID: Data] = [:]
    ) async -> Outcome {
        var refreshed = 0
        var failures: [Failure] = []
        let parser = self.parser
        let session = self.session
        let fetchOutcomes = await withTaskGroup(of: FetchOutcome.self) { group in
            for source in sources {
                let sourceID = source.id
                let sourceName = source.name
                let fetchPlan = SourceFeedFetchPlan(primaryURL: source.url, mirrorURL: source.mirrorURL)
                let primaryURL = fetchPlan.endpoints.first ?? source.url
                let mirrorURL = fetchPlan.endpoints.dropFirst().first
                let key = feedKeys[sourceID]
                group.addTask {
                    let startedAt = Date.now
                    do {
                        let feed = try await Self.fetchFeed(
                            from: primaryURL,
                            sourceName: sourceName,
                            decryptionKey: key,
                            parser: parser,
                            session: session
                        )
                        return FetchOutcome(
                            sourceID: sourceID,
                            feed: feed,
                            usedMirror: false,
                            duration: Date.now.timeIntervalSince(startedAt),
                            message: nil
                        )
                    } catch {
                        guard let mirrorURL else {
                            return FetchOutcome(
                                sourceID: sourceID,
                                feed: nil,
                                usedMirror: false,
                                duration: Date.now.timeIntervalSince(startedAt),
                                message: error.localizedDescription
                            )
                        }
                        do {
                            let feed = try await Self.fetchFeed(
                                from: mirrorURL,
                                sourceName: sourceName,
                                decryptionKey: key,
                                parser: parser,
                                session: session
                            )
                            return FetchOutcome(
                                sourceID: sourceID,
                                feed: feed,
                                usedMirror: true,
                                duration: Date.now.timeIntervalSince(startedAt),
                                message: nil
                            )
                        } catch {
                            return FetchOutcome(
                                sourceID: sourceID,
                                feed: nil,
                                usedMirror: false,
                                duration: Date.now.timeIntervalSince(startedAt),
                                message: error.localizedDescription
                            )
                        }
                    }
                }
            }
            var outcomes: [UUID: FetchOutcome] = [:]
            for await outcome in group { outcomes[outcome.sourceID] = outcome }
            return outcomes
        }

        for storedSource in sources {
            let sourceID = storedSource.id
            guard let outcome = fetchOutcomes[sourceID], let feed = outcome.feed else {
                storedSource.lastRefreshFailed = true
                try? context.save()
                failures.append(Failure(
                    id: sourceID,
                    sourceName: storedSource.name,
                    reason: fetchOutcomes[sourceID]?.message ?? "No validation result was returned."
                ))
                continue
            }
            do {
                storedSource.isUsingMirror = outcome.usedMirror
                storedSource.lastRefreshFailed = false
                for cached in cachedApps where cached.sourceID == sourceID { context.delete(cached) }
                for cached in cachedNews where cached.sourceID == sourceID { context.delete(cached) }
                for app in feed.apps {
                    context.insert(StoredDiscoverApp(
                        id: app.id,
                        name: app.name,
                        bundleIdentifier: app.bundleIdentifier,
                        version: app.version,
                        downloadURL: app.downloadURL,
                        iconURL: app.iconURL,
                        sourceID: sourceID,
                        subtitle: app.subtitle,
                        developerName: app.developerName,
                        developerURL: app.developerURL,
                        appDescription: app.appDescription,
                        releaseNotes: app.releaseNotes,
                        releaseDate: app.releaseDate,
                        minimumOSVersion: app.minimumOSVersion,
                        fileSizeBytes: app.fileSizeBytes,
                        screenshotURLs: app.screenshotURLs?.map(\.absoluteString),
                        capabilities: app.capabilities,
                        privacyURL: app.privacyURL,
                        appStoreID: app.appStoreID,
                        appStoreURL: app.appStoreURL,
                        sha256: app.sha256,
                        isTweaked: app.isTweaked,
                        isFreeAccountCompatible: app.isFreeAccountCompatible,
                        rating: app.rating,
                        category: app.category,
                        urlSchemes: app.urlSchemes,
                        embeddedExtensionIdentifiers: app.embeddedExtensionIdentifiers
                    ))
                }
                for news in feed.news {
                    context.insert(StoredRepoNews(
                        id: "\(sourceID.uuidString)-\(news.id)",
                        title: news.title,
                        date: news.date,
                        sourceID: sourceID,
                        sourceName: storedSource.name,
                        detail: news.detail,
                        url: news.url,
                        appBundleIdentifier: news.appBundleIdentifier,
                        appBundleIdentifiers: news.appBundleIdentifiers
                    ))
                }
                storedSource.lastRefreshedAt = .now
                storedSource.lastRefreshDuration = max(0, outcome.duration)
                try context.save()
                refreshed += 1
            } catch {
                failures.append(
                    Failure(id: sourceID, sourceName: storedSource.name, reason: error.localizedDescription)
                )
            }
        }

        return Outcome(refreshed: refreshed, failures: failures)
    }

    private static func fetchFeed(
        from sourceURL: URL,
        sourceName: String,
        decryptionKey: Data?,
        parser: SourceFeedParser,
        session: URLSession
    ) async throws -> ParsedSourceFeed {
        let requestURL = try resolvedRequestURL(for: sourceURL, parser: parser)
        var request = URLRequest(url: requestURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return try parser.parse(
            data,
            sourceURL: sourceURL,
            sourceName: sourceName,
            decryptionKey: decryptionKey
        )
    }

    private static func resolvedRequestURL(for sourceURL: URL, parser: SourceFeedParser) throws -> URL {
        let normalized = try parser.normalizeSourceURL(sourceURL)
        guard normalized.host?.lowercased() == "github.com" else { return normalized }
        return try parser.githubReleasesURL(for: normalized)
    }
}
