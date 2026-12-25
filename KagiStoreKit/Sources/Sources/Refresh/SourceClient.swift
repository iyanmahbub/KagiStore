//
//  SourceClient.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One accepted source fetch and whether it came from an offline cache fallback.
public struct SourceFetchResult: Sendable {
    public let source: AppSource
    public let usedCachedFallback: Bool

    public init(source: AppSource, usedCachedFallback: Bool) {
        self.source = source
        self.usedCachedFallback = usedCachedFallback
    }
}

private struct GitHubRepositorySearchResponse: Decodable {
    struct Repository: Decodable {
        struct Owner: Decodable { let login: String }
        struct License: Decodable { let spdxID: String?; enum CodingKeys: String, CodingKey { case spdxID = "spdx_id" } }
        let fullName: String
        let description: String?
        let topics: [String]?
        let language: String?
        let stars: Int
        let updatedAt: String?
        let license: License?
        let archived: Bool
        let owner: Owner
        private enum CodingKeys: String, CodingKey {
            case fullName = "full_name", description, topics, language
            case stars = "stargazers_count", updatedAt = "updated_at", license, archived, owner
        }
    }
    let items: [Repository]
}

/// Bounds total and per-host source-feed requests, and removes cancelled
/// requests from the wait queue so abandoned refreshes do not accumulate.
actor SourceHostRequestLimiter {
    private struct Waiter {
        let id: UUID
        let host: String
        let continuation: CheckedContinuation<Void, Error>
    }

    private var activeRequests = 0
    private var activeByHost: [String: Int] = [:]
    private var waiters: [Waiter] = []
    private let maximumRequests: Int
    private let maximumPerHost: Int

    init(maximumConcurrentRequests: Int = 4, maximumConcurrentPerHost: Int = 4) {
        precondition(maximumConcurrentRequests > 0)
        precondition(maximumConcurrentPerHost > 0)
        maximumRequests = maximumConcurrentRequests
        maximumPerHost = maximumConcurrentPerHost
    }

    func acquire(_ host: String) async throws {
        try Task.checkCancellation()
        if canAcquire(host) {
            activeRequests += 1
            activeByHost[host, default: 0] += 1
            return
        }

        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append(Waiter(id: waiterID, host: host, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID) }
        }
    }

    func queuedRequestCount(for host: String) -> Int {
        waiters.filter { $0.host == host }.count
    }

    func release(_ host: String) {
        let remainingForHost = (activeByHost[host] ?? 1) - 1
        activeByHost[host] = remainingForHost > 0 ? remainingForHost : nil
        activeRequests = max(0, activeRequests - 1)

        guard let nextIndex = waiters.firstIndex(where: { canAcquire($0.host) }) else { return }
        let next = waiters.remove(at: nextIndex)
        activeRequests += 1
        activeByHost[next.host, default: 0] += 1
        // Transfer the released permit directly to the next eligible waiter.
        next.continuation.resume()
    }

    private func canAcquire(_ host: String) -> Bool {
        activeRequests < maximumRequests && (activeByHost[host] ?? 0) < maximumPerHost
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let cancelled = waiters.remove(at: index)
        cancelled.continuation.resume(throwing: CancellationError())
    }
}

/// Coalesces identical feed requests and bounds simultaneous work per host.
/// Each caller awaits the shared result; a slow endpoint cannot create an
/// unbounded fan-out of requests when several screens refresh together.
private actor SourceRequestCoordinator {
    private struct SharedRequest {
        let task: Task<SourceFetchResult, Error>
        var waiters: Set<UUID>
    }

    private var requests: [URL: SharedRequest] = [:]
    private let hostLimiter = SourceHostRequestLimiter()

    func run(
        for url: URL,
        operation: @escaping @Sendable () async throws -> SourceFetchResult
    ) async throws -> SourceFetchResult {
        try Task.checkCancellation()
        let waiterID = UUID()
        let task: Task<SourceFetchResult, Error>

        if var shared = requests[url] {
            shared.waiters.insert(waiterID)
            requests[url] = shared
            task = shared.task
        } else {
            let host = url.host?.lowercased() ?? url.absoluteString
            let created = Task {
                try await withHostPermit(host, operation: operation)
            }
            requests[url] = SharedRequest(task: created, waiters: [waiterID])
            task = created
        }

        return try await withTaskCancellationHandler {
            do {
                let result = try await task.value
                try Task.checkCancellation()
                finishWaiter(for: url, id: waiterID)
                return result
            } catch {
                finishWaiter(for: url, id: waiterID)
                throw error
            }
        } onCancel: {
            Task { await self.cancelWaiter(for: url, id: waiterID) }
        }
    }

    private func finishWaiter(for url: URL, id: UUID) {
        guard var shared = requests[url], shared.waiters.remove(id) != nil else { return }
        if shared.waiters.isEmpty {
            requests.removeValue(forKey: url)
        } else {
            requests[url] = shared
        }
    }

    private func cancelWaiter(for url: URL, id: UUID) {
        guard var shared = requests[url], shared.waiters.remove(id) != nil else { return }
        if shared.waiters.isEmpty {
            requests.removeValue(forKey: url)
            shared.task.cancel()
        } else {
            requests[url] = shared
        }
    }

    private func withHostPermit(
        _ host: String,
        operation: @escaping @Sendable () async throws -> SourceFetchResult
    ) async throws -> SourceFetchResult {
        try await hostLimiter.acquire(host)
        do {
            try Task.checkCancellation()
            let result = try await operation()
            await hostLimiter.release(host)
            return result
        } catch {
            await hostLimiter.release(host)
            throw error
        }
    }
}

/// Fetches source feeds with conditional requests and a disk cache.
///
/// Feed operators publish JSON that changes rarely; `SourceClient` therefore
/// keeps the last accepted body per feed with its ETag and Last-Modified
/// validators, sends conditional requests, and falls back to the cached body
/// when the network is unreachable. Parsing itself lives in
/// `SourceManifestParser` so this type stays about transport only.
public final class SourceClient: @unchecked Sendable {
    /// One cached feed body with its validators.
    public struct CacheEntry: Codable, Sendable {
        public let body: Data
        public let etag: String?
        public let lastModified: String?
        public let fetchedAt: Date
    }

    private struct CachedFeed: Codable {
        var entry: CacheEntry
    }

    private let http: HTTPClient
    private let parser: SourceManifestParser
    private let cacheDirectory: URL
    private let requestCoordinator = SourceRequestCoordinator()
    private let queue = DispatchQueue(label: "kagistore.sourceclient")
    private let log: StoreLog

    public init(
        http: HTTPClient? = nil,
        parser: SourceManifestParser = SourceManifestParser(),
        cacheDirectory: URL? = nil,
        log: StoreLog = .shared
    ) {
        self.http = http ?? URLSessionHTTPClient()
        self.parser = parser
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let base =
                FileManager.default.urls(
                    for: .cachesDirectory,
                    in: .userDomainMask
                ).first
                ?? FileManager.default.temporaryDirectory
            self.cacheDirectory = base.appendingPathComponent(
                "KagiStore/Sources",
                isDirectory: true)
        }
        self.log = log
    }

    /// Fetches and parses a feed, using the cache when the server says the
    /// body is unchanged or the network fails.
    /// Bearer token attached to requests for GitHub hosts. The app sets
    /// this from its credential store; `nil` sends unauthenticated.
    public var githubToken: String?

    public func fetch(_ record: SourceRecord, allowCacheFallback: Bool = true) async throws -> AppSource {
        let result = try await fetchWithStatus(record, allowCacheFallback: allowCacheFallback)
        return result.source
    }

    /// Searches GitHub's live public repository catalog for potential
    /// AltStore/SideStore publishers. Results are untrusted candidates, not
    /// validated feeds and are never persisted by this method.
    public func searchGitHubRepositories(query rawQuery: String) async throws -> [SourceDiscoveryCandidate] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count <= 100,
            !query.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw SourceDiscoveryError.invalidQuery }

        let searchTerm = query.isEmpty
            ? "topic:altstore-source"
            : "\(query) altstore source in:name,description,readme"
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/search/repositories"
        components.queryItems = [
            URLQueryItem(name: "q", value: searchTerm),
            URLQueryItem(name: "sort", value: "stars"),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "per_page", value: "30"),
        ]
        guard let url = components.url else { throw SourceDiscoveryError.invalidQuery }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        do {
            let (data, response) = try await http.data(for: request, maximumSize: 2 * 1_024 * 1_024)
            guard response.url?.scheme?.lowercased() == "https",
                response.url?.host?.lowercased() == "api.github.com"
            else { throw SourceDiscoveryError.catalogUnavailable }
            guard response.statusCode == 200 else {
                if response.statusCode == 403 || response.statusCode == 429
                    || response.statusCode >= 500
                {
                    throw SourceDiscoveryError.catalogUnavailable
                }
                throw StoreError.httpStatus(code: response.statusCode, url: "https://api.github.com/search/repositories")
            }
            do {
                try SourceJSONDocumentSafety.validate(
                    data, maximumByteCount: 2 * 1_024 * 1_024, maximumNestingDepth: 32)
            } catch {
                throw SourceDiscoveryError.malformedCatalog
            }
            let decoded: GitHubRepositorySearchResponse
            do {
                decoded = try JSONDecoder().decode(GitHubRepositorySearchResponse.self, from: data)
            } catch {
                throw SourceDiscoveryError.malformedCatalog
            }
            guard decoded.items.count <= 30 else { throw SourceDiscoveryError.malformedCatalog }
            return try decoded.items.map { item in
                let parts = item.fullName.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 2,
                    parts[0].caseInsensitiveCompare(item.owner.login) == .orderedSame,
                    let repository = try? GitHubRepository(item.fullName),
                    repository.owner.caseInsensitiveCompare(item.owner.login) == .orderedSame
                else { throw SourceDiscoveryError.unsupportedRepository }
                return SourceDiscoveryCandidate(
                    repository: repository,
                    summary: item.description,
                    topics: item.topics ?? [],
                    language: item.language,
                    stars: item.stars,
                    updatedAt: item.updatedAt,
                    license: item.license?.spdxID,
                    isArchived: item.archived)
            }
        } catch let error as SourceDiscoveryError {
            throw error
        } catch let error as StoreError {
            if case .responseTooLarge = error { throw SourceDiscoveryError.malformedCatalog }
            throw SourceDiscoveryError.catalogUnavailable
        } catch {
            throw SourceDiscoveryError.catalogUnavailable
        }
    }

    /// Fetches a source and explicitly reports when offline content came from
    /// the last accepted cache entry rather than a fresh or conditional response.
    public func fetchWithStatus(
        _ record: SourceRecord, allowCacheFallback: Bool = true
    ) async throws -> SourceFetchResult {
        try await requestCoordinator.run(for: record.feedURL) { [self] in
            try await performFetch(record, allowCacheFallback: allowCacheFallback)
        }
    }

    private func performFetch(
        _ record: SourceRecord,
        allowCacheFallback: Bool
    ) async throws -> SourceFetchResult {
        do {
            _ = try SourceURLIdentity.normalizedURL(record.feedURL, requireHTTPS: false)
        } catch {
            throw StoreError.preconditionFailed(
                "The source URL is not a safe public HTTP(S) endpoint.")
        }
        var request = URLRequest(url: record.feedURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        applyGitHubAuthorization(&request)
        if let entry = cachedFeed(for: record.feedURL) {
            if let etag = entry.etag {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            if let modified = entry.lastModified {
                request.setValue(modified, forHTTPHeaderField: "If-Modified-Since")
            }
        }

        do {
            let (data, response) = try await http.data(
                for: request,
                maximumSize: Int64(SourceJSONDocumentSafety.maximumByteCount))
            switch response.statusCode {
            case 200:
                let source = try parseBody(data, feedURL: record.feedURL)
                storeCache(
                    CacheEntry(
                        body: data,
                        etag: response.value(forHTTPHeaderField: "ETag"),
                        lastModified: response.value(forHTTPHeaderField: "Last-Modified"),
                        fetchedAt: Date()),
                    for: record.feedURL)
                log.debug("sources", "Fetched \(record.feedURL.host ?? "?") with \(source.apps.count) apps")
                return SourceFetchResult(source: source, usedCachedFallback: false)
            case 304:
                if let entry = cachedFeed(for: record.feedURL) {
                    return SourceFetchResult(
                        source: try parseBody(entry.body, feedURL: record.feedURL),
                        usedCachedFallback: false)
                }
                throw StoreError.httpStatus(code: 304, url: record.feedURL.absoluteString)
            default:
                throw StoreError.httpStatus(
                    code: response.statusCode,
                    url: record.feedURL.absoluteString)
            }
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            // Offline is the one failure worth papering over with a cached
            // copy: a transport error or an explicit network-unavailable
            // store error means the feed may still be readable from disk.
            let offline: Bool
            if let storeError = error as? StoreError, case .networkUnavailable = storeError {
                offline = true
            } else if error is URLError {
                offline = true
            } else {
                offline = false
            }
            guard allowCacheFallback, offline,
                let entry = cachedFeed(for: record.feedURL)
            else {
                throw map(error, url: record.feedURL)
            }
            log.notice("sources", "Offline; using cached copy of \(record.feedURL.host ?? "?")")
            return SourceFetchResult(
                source: try parseBody(entry.body, feedURL: record.feedURL),
                usedCachedFallback: true)
        }
    }

    /// Parses a feed body, falling back to a repository release list when
    /// the URL points at one and the body is that list instead of a feed.
    /// Adds `Authorization` only for GitHub-owned hosts, so a token for
    /// private release feeds never leaks to third-party source URLs.
    private func applyGitHubAuthorization(_ request: inout URLRequest) {
        guard let githubToken,
            let host = request.url?.host?.lowercased()
        else { return }
        let isGitHub =
            host == "github.com"
            || host.hasSuffix(".github.com")
            || host == "api.github.com"
            || host.hasSuffix(".githubusercontent.com")
        guard isGitHub else { return }
        request.setValue("Bearer \(githubToken)", forHTTPHeaderField: "Authorization")
    }

    private func parseBody(_ data: Data, feedURL: URL) throws -> AppSource {
        do {
            return try parser.parse(data, feedURL: feedURL)
        } catch let parseError {
            do {
                try SourceJSONDocumentSafety.validate(data)
            } catch {
                throw parseError
            }
            if let source = Self.releaseSource(from: data, feedURL: feedURL) {
                return source
            }
            throw parseError
        }
    }

    /// Wraps a repository's releases into the single-app source shape the
    /// catalog expects. The bundle identifier is a placeholder derived
    /// from the repository; installing a package reveals its real one.
    static func releaseSource(from data: Data, feedURL: URL) -> AppSource? {
        guard let repo = GitHubRepository.parse(sourceURL: feedURL) else { return nil }
        guard let versions = try? ReleaseFeedResolver.versions(fromReleases: data),
            !versions.isEmpty
        else { return nil }
        let app = StoreApp(
            bundleIdentifier: repo.placeholderBundleIdentifier,
            name: repo.name,
            developerName: repo.owner,
            category: .development,
            versions: versions)
        return AppSource(id: feedURL, name: repo.slug, apps: [app])
    }

    /// Returns the cached body for a feed, if one exists.
    public func cachedFeed(for url: URL) -> CacheEntry? {
        queue.sync {
            guard let data = try? Data(contentsOf: cacheFile(for: url)),
                let cached = try? JSONDecoder().decode(CachedFeed.self, from: data)
            else {
                return nil
            }
            return cached.entry
        }
    }

    /// Drops the cached body for a feed.
    public func clearCache(for url: URL) {
        queue.sync {
            try? FileManager.default.removeItem(at: cacheFile(for: url))
        }
    }

    // MARK: - Private

    private func storeCache(_ entry: CacheEntry, for url: URL) {
        queue.sync {
            let file = cacheFile(for: url)
            try? FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            if let data = try? encoder.encode(CachedFeed(entry: entry)) {
                try? data.write(to: file, options: .atomic)
            }
        }
    }

    private func cacheFile(for url: URL) -> URL {
        let digest = SHA256.hash(Array(url.absoluteString.utf8)).hexEncodedString
        return cacheDirectory.appendingPathComponent("\(digest).json")
    }

    private func map(_ error: Error, url: URL) -> Error {
        if let storeError = error as? StoreError {
            return storeError
        }
        if let urlError = error as? URLError, urlError.code != .cancelled {
            return StoreError.networkUnavailable(urlError.localizedDescription)
        }
        if error is DecodingError || error is CocoaError {
            return StoreError.decodingFailed(error.localizedDescription)
        }
        return StoreError.networkUnavailable("\(url.host ?? "?"): \(error.localizedDescription)")
    }
}
