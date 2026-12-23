//
//  SourceRefreshProvenanceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

/// Refresh provenance for one source: the first success sets the
/// baseline without claiming a delta, later successes record the
/// version delta against it, and a failure never rewrites the last
/// good story — it only counts the streak and stamps the attempt.
@MainActor
final class SourceRefreshProvenanceTests: XCTestCase {
    private final class ScriptedHTTP: HTTPClient, @unchecked Sendable {
        enum Step {
            case ok(etag: String?, body: String)
            case notModified
            case offline
            case fail
        }

        private let lock = NSLock()
        private var steps: [Step]

        init(_ steps: [Step]) {
            self.steps = steps
        }

        private func next() throws -> Step {
            lock.lock()
            defer { lock.unlock() }
            guard !steps.isEmpty else {
                throw StoreError.networkUnavailable("script exhausted")
            }
            return steps.removeFirst()
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url ?? URL(string: "https://feeds.test/")!
            switch try next() {
            case .ok(let etag, let body):
                var headers = ["Content-Type": "application/json"]
                if let etag { headers["ETag"] = etag }
                let response = HTTPURLResponse(
                    url: url, statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers)!
                return (Data(body.utf8), response)
            case .notModified:
                let response = HTTPURLResponse(
                    url: url, statusCode: 304,
                    httpVersion: "HTTP/1.1",
                    headerFields: [:])!
                return (Data(), response)
            case .offline:
                throw URLError(.notConnectedToInternet)
            case .fail:
                // A server error, not a transport one: the offline
                // cache fallback must not swallow this failure.
                throw StoreError.httpStatus(
                    code: 500,
                    url: url.absoluteString)
            }
        }

        func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
            throw StoreError.networkUnavailable("not used")
        }

        func bytes(
            for request: URLRequest, limit: Int64?,
            onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
        ) async throws -> HTTPURLResponse {
            throw StoreError.networkUnavailable("not used")
        }
    }

    private var directory: URL!
    private var feedURL: URL { URL(string: "https://feeds.test/catalog.json")! }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "provenance-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        // Seed one enabled record through the JSON the store persists.
        let record = SourceRecord(
            feedURL: feedURL,
            displayName: "Feed", sortOrder: 0)
        try JSONEncoder().encode([record])
            .write(to: directory.appendingPathComponent("sources.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func feed(_ apps: [(String, String)]) -> String {
        let entries = apps.map { bundleIdentifier, version in
            """
            {"bundleIdentifier":"\(bundleIdentifier)",
             "name":"\(bundleIdentifier)",
             "versions":[{"version":"\(version)",
                          "downloadURL":"https://feeds.test/\(bundleIdentifier).ipa"}]}
            """
        }.joined(separator: ",")
        return #"{"name":"Feed","apps":[\#(entries)]}"#
    }

    private func makeStore(_ http: ScriptedHTTP) -> SourceStore {
        let client = SourceClient(
            http: http,
            cacheDirectory:
                directory
                .appendingPathComponent("cache"))
        return SourceStore(
            client: client,
            fileURL: directory.appendingPathComponent("sources.json"))
    }

    private func seedRecord(lastChecked: Date?) throws {
        let record = SourceRecord(
            feedURL: feedURL,
            displayName: "Feed",
            sortOrder: 0,
            lastChecked: lastChecked)
        try JSONEncoder().encode([record])
            .write(to: directory.appendingPathComponent("sources.json"))
    }

    func testManualPolicyDoesNotCheckSourcesOnForeground() async throws {
        try seedRecord(lastChecked: nil)
        let store = makeStore(ScriptedHTTP([]))
        await store.load()

        await store.refreshIfDue(
            policy: .manual, now: Date(timeIntervalSince1970: 100_000))

        XCTAssertNil(try XCTUnwrap(store.records.first).lastChecked)
    }

    func testAutomaticPolicySkipsRecentlyCheckedSources() async throws {
        let now = Date(timeIntervalSince1970: 100_000)
        try seedRecord(lastChecked: now.addingTimeInterval(-60 * 60))
        let store = makeStore(ScriptedHTTP([]))
        await store.load()

        await store.refreshIfDue(policy: .automatic, now: now)

        XCTAssertEqual(
            try XCTUnwrap(store.records.first).lastChecked,
            now.addingTimeInterval(-60 * 60))
        XCTAssertEqual(try XCTUnwrap(store.records.first).failureStreak, 0)
    }

    func testAutomaticPolicyRefreshesStaleSources() async throws {
        let oldCheck = Date(timeIntervalSince1970: 1)
        try seedRecord(lastChecked: oldCheck)
        let store = makeStore(
            ScriptedHTTP([
                .ok(etag: "v1", body: feed([("com.a", "1.0")]))
            ]))
        await store.load()

        await store.refreshIfDue(policy: .automatic, now: Date())

        let record = try XCTUnwrap(store.records.first)
        XCTAssertNotEqual(record.lastChecked, oldCheck)
        XCTAssertNotNil(record.lastRefreshed)
        XCTAssertEqual(record.failureStreak, 0)
    }

    func testFirstSuccessSetsTheBaselineWithoutClaimingDelta() async throws {
        let store = makeStore(
            ScriptedHTTP([
                .ok(etag: "v1", body: feed([("com.a", "1.0"), ("com.b", "1.0")]))
            ]))
        await store.load()
        await store.refreshAll()

        let record = try XCTUnwrap(store.records.first)
        XCTAssertNotNil(record.lastChecked, "the attempt is stamped")
        XCTAssertNotNil(record.lastRefreshed, "the success is stamped")
        XCTAssertEqual(record.failureStreak, 0)
        XCTAssertNil(record.lastError)
        XCTAssertNil(
            record.lastChange,
            "a first check has no baseline to diff against")
    }

    func testSecondSuccessRecordsTheVersionDelta() async throws {
        let store = makeStore(
            ScriptedHTTP([
                .ok(etag: "v1", body: feed([("com.a", "1.0"), ("com.c", "1.0")])),
                .ok(etag: "v2", body: feed([("com.a", "2.0"), ("com.b", "1.0")])),
            ]))
        await store.load()
        await store.refreshAll()
        await store.refreshAll()

        let record = try XCTUnwrap(store.records.first)
        XCTAssertEqual(
            record.lastChange,
            SourceChangeSummary(
                addedApps: 1,
                removedApps: 1,
                updatedApps: 1),
            "com.b added, com.c removed, com.a updated")
        XCTAssertEqual(record.failureStreak, 0)
    }

    func testFailedRefreshPreservesLastGoodProvenanceAndCountsTheStreak() async throws {
        let store = makeStore(
            ScriptedHTTP([
                .ok(etag: "v1", body: feed([("com.a", "1.0")])),
                .fail,
                .fail,
            ]))
        await store.load()
        await store.refreshAll()
        let good = try XCTUnwrap(store.records.first)
        let goodRefreshed = try XCTUnwrap(good.lastRefreshed)

        await store.refreshAll()
        let afterFirst = try XCTUnwrap(store.records.first)
        XCTAssertEqual(afterFirst.failureStreak, 1)
        XCTAssertNotNil(afterFirst.lastError)
        XCTAssertEqual(
            afterFirst.lastRefreshed, goodRefreshed,
            "a failure never becomes the last success")
        XCTAssertNil(
            afterFirst.lastChange,
            "the failure rewrites nothing about the baseline")

        await store.refreshAll()
        let afterSecond = try XCTUnwrap(store.records.first)
        XCTAssertEqual(
            afterSecond.failureStreak, 2,
            "consecutive failures accumulate")
        XCTAssertEqual(afterSecond.lastRefreshed, goodRefreshed)
    }

    func testRecoveryResetsTheStreakAndUnchangedContentMeansNoChange() async throws {
        let body = feed([("com.a", "1.0")])
        let store = makeStore(
            ScriptedHTTP([
                .ok(etag: "v1", body: body),
                .fail,
                .ok(etag: "v1", body: body),
            ]))
        await store.load()
        await store.refreshAll()
        await store.refreshAll()

        let failed = try XCTUnwrap(store.records.first)
        XCTAssertEqual(failed.failureStreak, 1)

        await store.refreshAll()
        let recovered = try XCTUnwrap(store.records.first)
        XCTAssertEqual(recovered.failureStreak, 0, "success resets the streak")
        XCTAssertNil(recovered.lastError)
        XCTAssertEqual(
            recovered.lastChange?.isNoChange, true,
            "the same catalog is honestly 'no changes'")
        XCTAssertNotNil(recovered.lastRefreshed)
    }

    func testNotModifiedReportsNoChangeAgainstTheCachedBaseline() async throws {
        let store = makeStore(
            ScriptedHTTP([
                .ok(etag: "v1", body: feed([("com.a", "1.0")])),
                .notModified,
            ]))
        await store.load()
        await store.refreshAll()
        let first = try XCTUnwrap(store.records.first)
        XCTAssertNil(first.lastChange)

        await store.refreshAll()
        let second = try XCTUnwrap(store.records.first)
        XCTAssertEqual(
            second.lastChange?.isNoChange, true,
            "304 means the cached baseline still matches")
        XCTAssertEqual(second.failureStreak, 0)
        XCTAssertNotNil(second.lastRefreshed)
    }

    func testOfflineRefreshMarksStaleCacheAndPreservesLastGoodCatalog() async throws {
        let store = makeStore(
            ScriptedHTTP([
                .ok(etag: "v1", body: feed([("com.a", "1.0")])),
                .offline,
            ]))
        await store.load()
        await store.refreshAll()
        let first = try XCTUnwrap(store.records.first)
        let lastSuccessfulRefresh = try XCTUnwrap(first.lastRefreshed)
        XCTAssertEqual(store.catalog.appCount, 1)

        await store.refreshAll()
        let stale = try XCTUnwrap(store.records.first)
        XCTAssertEqual(stale.lastRefreshed, lastSuccessfulRefresh)
        XCTAssertEqual(stale.lastError, "Offline; showing the last accepted cached feed.")
        XCTAssertEqual(stale.failureStreak, 1)
        XCTAssertEqual(store.catalog.appCount, 1)
    }
}
