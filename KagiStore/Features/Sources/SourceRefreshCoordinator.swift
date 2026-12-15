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
    private struct FetchRequest: Sendable {
        let sourceID: UUID
        let sourceName: String
        let primaryURL: URL
        let mirrorURL: URL?
        let decryptionKey: Data?
        let githubBundleIdentifier: String?
        let githubAssetPattern: String?
        let githubWorkflow: String?
        let githubBranch: String?
        let githubMarketingVersion: String?
        let githubToken: String?
    }

    private struct CacheContext {
        let apps: [StoredDiscoverApp]
        let news: [StoredRepoNews]
        let modelContext: ModelContext
    }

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
        feedKeys: [UUID: Data] = [:],
        githubTokens: [UUID: String] = [:]
    ) async -> Outcome {
        let outcomes = await fetchOutcomes(sources: sources, feedKeys: feedKeys, githubTokens: githubTokens)
        var refreshed = 0
        var failures: [Failure] = []
        for source in sources {
            guard let outcome = outcomes[source.id], let feed = outcome.feed else {
                source.lastRefreshFailed = true
                try? context.save()
                failures.append(Failure(
                    id: source.id,
                    sourceName: source.name,
                    reason: outcomes[source.id]?.message ?? "No validation result was returned."
                ))
                continue
            }
            do {
                try persist(
                    feed,
                    outcome: outcome,
                    for: source,
                    cache: CacheContext(apps: cachedApps, news: cachedNews, modelContext: context)
                )
                refreshed += 1
            } catch {
                failures.append(Failure(
                    id: source.id,
                    sourceName: source.name,
                    reason: error.localizedDescription
                ))
            }
        }
        return Outcome(refreshed: refreshed, failures: failures)
    }

    @MainActor
    private func fetchOutcomes(
        sources: [StoredRepoSource],
        feedKeys: [UUID: Data],
        githubTokens: [UUID: String]
    ) async -> [UUID: FetchOutcome] {
        let parser = self.parser
        let session = self.session
        return await withTaskGroup(of: FetchOutcome.self) { group in
            for source in sources {
                let plan = SourceFeedFetchPlan(primaryURL: source.url, mirrorURL: source.mirrorURL)
                let request = FetchRequest(
                    sourceID: source.id,
                    sourceName: source.name,
                    primaryURL: plan.endpoints.first ?? source.url,
                    mirrorURL: plan.endpoints.dropFirst().first,
                    decryptionKey: feedKeys[source.id],
                    githubBundleIdentifier: source.githubBundleIdentifier,
                    githubAssetPattern: source.githubAssetPattern,
                    githubWorkflow: source.githubWorkflow,
                    githubBranch: source.githubBranch,
                    githubMarketingVersion: source.githubMarketingVersion,
                    githubToken: githubTokens[source.id]
                )
                group.addTask {
                    await Self.fetchOutcome(request, parser: parser, session: session)
                }
            }
            var outcomes: [UUID: FetchOutcome] = [:]
            for await outcome in group { outcomes[outcome.sourceID] = outcome }
            return outcomes
        }
    }

    private static func fetchOutcome(
        _ request: FetchRequest,
        parser: SourceFeedParser,
        session: URLSession
    ) async -> FetchOutcome {
        let startedAt = Date.now
        do {
            let feed = try await fetchConfiguredFeed(request, parser: parser, session: session)
            return FetchOutcome(
                sourceID: request.sourceID,
                feed: feed,
                usedMirror: false,
                duration: Date.now.timeIntervalSince(startedAt),
                message: nil
            )
        } catch {
            guard let mirrorURL = request.mirrorURL else {
                return failedOutcome(request, error: error, startedAt: startedAt)
            }
            do {
                let mirrorRequest = FetchRequest(
                    sourceID: request.sourceID,
                    sourceName: request.sourceName,
                    primaryURL: mirrorURL,
                    mirrorURL: nil,
                    decryptionKey: request.decryptionKey,
                    githubBundleIdentifier: request.githubBundleIdentifier,
                    githubAssetPattern: request.githubAssetPattern,
                    githubWorkflow: request.githubWorkflow,
                    githubBranch: request.githubBranch,
                    githubMarketingVersion: request.githubMarketingVersion,
                    githubToken: request.githubToken
                )
                let feed = try await fetchConfiguredFeed(mirrorRequest, parser: parser, session: session)
                return FetchOutcome(
                    sourceID: request.sourceID,
                    feed: feed,
                    usedMirror: true,
                    duration: Date.now.timeIntervalSince(startedAt),
                    message: nil
                )
            } catch {
                return failedOutcome(request, error: error, startedAt: startedAt)
            }
        }
    }

    private static func failedOutcome(
        _ request: FetchRequest,
        error: any Error,
        startedAt: Date
    ) -> FetchOutcome {
        FetchOutcome(
            sourceID: request.sourceID,
            feed: nil,
            usedMirror: false,
            duration: Date.now.timeIntervalSince(startedAt),
            message: error.localizedDescription
        )
    }

    @MainActor
    private func persist(
        _ feed: ParsedSourceFeed,
        outcome: FetchOutcome,
        for source: StoredRepoSource,
        cache: CacheContext
    ) throws {
        source.isUsingMirror = outcome.usedMirror
        source.lastRefreshFailed = false
        for cached in cache.apps where cached.sourceID == source.id {
            cache.modelContext.delete(cached)
        }
        for cached in cache.news where cached.sourceID == source.id {
            cache.modelContext.delete(cached)
        }
        insertApps(feed.apps, sourceID: source.id, context: cache.modelContext)
        insertNews(feed.news, source: source, context: cache.modelContext)
        source.lastRefreshedAt = .now
        source.lastRefreshDuration = max(0, outcome.duration)
        try cache.modelContext.save()
    }

    @MainActor
    private func insertApps(_ apps: [AppPackage], sourceID: UUID, context: ModelContext) {
        for app in apps {
            context.insert(StoredDiscoverApp(
                id: app.id,
                name: app.name,
                bundleIdentifier: app.bundleIdentifier,
                version: app.version,
                downloadURL: app.downloadURL,
                buildNumber: app.buildNumber,
                updateIdentifier: app.updateIdentifier,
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
                patreonURL: app.patreonURL,
                requiresPatreon: app.requiresPatreon,
                isTweaked: app.isTweaked,
                isFreeAccountCompatible: app.isFreeAccountCompatible,
                rating: app.rating,
                category: app.category,
                urlSchemes: app.urlSchemes,
                embeddedExtensionIdentifiers: app.embeddedExtensionIdentifiers
            ))
        }
    }

    @MainActor
    private func insertNews(_ newsItems: [RepoNewsItem], source: StoredRepoSource, context: ModelContext) {
        for news in newsItems {
            context.insert(StoredRepoNews(
                id: "\(source.id.uuidString)-\(news.id)",
                title: news.title,
                date: news.date,
                sourceID: source.id,
                sourceName: source.name,
                detail: news.detail,
                url: news.url,
                appBundleIdentifier: news.appBundleIdentifier,
                appBundleIdentifiers: news.appBundleIdentifiers
            ))
        }
    }

    private static func fetchConfiguredFeed(
        _ request: FetchRequest,
        parser: SourceFeedParser,
        session: URLSession
    ) async throws -> ParsedSourceFeed {
        guard let bundleIdentifier = request.githubBundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleIdentifier.isEmpty,
              request.primaryURL.host?.lowercased() == "github.com" else {
            return try await fetchFeed(
                from: request.primaryURL,
                sourceName: request.sourceName,
                decryptionKey: request.decryptionKey,
                parser: parser,
                session: session,
                githubAssetPattern: request.githubAssetPattern,
                githubBundleIdentifier: request.githubBundleIdentifier
            )
        }
        let resolver = GitHubUpdateResolver(session: session)
        let pattern: String
        if let configuredPattern = request.githubAssetPattern?.trimmingCharacters(in: .whitespacesAndNewlines),
           !configuredPattern.isEmpty {
            pattern = configuredPattern
        } else {
            pattern = "*.ipa"
        }
        let packages: [AppPackage]
        if let workflow = request.githubWorkflow?.trimmingCharacters(in: .whitespacesAndNewlines), !workflow.isEmpty {
            guard let branch = request.githubBranch?.trimmingCharacters(in: .whitespacesAndNewlines), !branch.isEmpty else {
                throw GitHubUpdateResolverError.workflowNotFound("branch not configured")
            }
            let marketingVersion: String
            if let configuredVersion = request.githubMarketingVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
               !configuredVersion.isEmpty {
                marketingVersion = configuredVersion
            } else {
                marketingVersion = "Unknown"
            }
            packages = try await resolver.workflowArtifacts(
                repositoryURL: request.primaryURL,
                bundleIdentifier: bundleIdentifier,
                marketingVersion: marketingVersion,
                workflow: workflow,
                branch: branch,
                assetPattern: pattern,
                token: request.githubToken,
                sourceID: request.sourceID
            )
        } else {
            packages = try await resolver.releases(
                repositoryURL: request.primaryURL,
                bundleIdentifier: bundleIdentifier,
                assetPattern: pattern,
                token: request.githubToken,
                sourceID: request.sourceID
            )
        }
        let normalized = try parser.normalizeSourceURL(request.primaryURL)
        return ParsedSourceFeed(
            source: RepoSource(id: request.sourceID, name: request.sourceName, url: normalized),
            apps: packages,
            news: []
        )
    }

    private static func fetchFeed(
        from sourceURL: URL,
        sourceName: String,
        decryptionKey: Data?,
        parser: SourceFeedParser,
        session: URLSession,
        githubAssetPattern: String? = nil,
        githubBundleIdentifier: String? = nil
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
            decryptionKey: decryptionKey,
            githubAssetPattern: githubAssetPattern,
            githubBundleIdentifier: githubBundleIdentifier
        )
    }

    private static func resolvedRequestURL(for sourceURL: URL, parser: SourceFeedParser) throws -> URL {
        let normalized = try parser.normalizeSourceURL(sourceURL)
        guard normalized.host?.lowercased() == "github.com" else { return normalized }
        return try parser.githubReleasesURL(for: normalized)
    }
}
