//
//  SourcePersistenceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class SourcePersistenceTests: XCTestCase {
    func testCorruptSourceFileIsPreservedAndDoesNotPreventLaunchState() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "source-restore-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sources.json")
        let corrupt = Data("{ invalid source data".utf8)
        try corrupt.write(to: file)

        let store = SourceStore(client: SourceClient(), fileURL: file)
        await store.load()

        XCTAssertTrue(store.records.isEmpty)
        XCTAssertNotNil(store.persistenceError)
        XCTAssertEqual(
            try Data(contentsOf: file), corrupt,
            "corrupt source data must not be silently overwritten")
    }

    func testLegacySourceRecordDefaultsToFeedManagedName() throws {
        let legacy = """
            {"feedURL":"https://feeds.example/test.json","displayName":"feeds.example"}
            """
        let record = try JSONDecoder().decode(SourceRecord.self, from: Data(legacy.utf8))
        XCTAssertEqual(record.displayName, "feeds.example")
        XCTAssertFalse(record.hasCustomDisplayName)
    }

    func testDiscoveryProvenancePersistsAndLegacyRecordsMigrate() throws {
        let repository = URL(string: "https://github.com/Publisher/Feed")!
        let record = SourceRecord(
            feedURL: URL(string: "https://api.github.com/repos/Publisher/Feed/releases")!,
            origin: .discovered,
            discoveryProvider: "GitHub",
            discoveryReference: repository)
        let restored = try JSONDecoder().decode(
            SourceRecord.self,
            from: JSONEncoder().encode(record))
        XCTAssertEqual(restored.origin, .discovered)
        XCTAssertEqual(restored.discoveryProvider, "GitHub")
        XCTAssertEqual(restored.discoveryReference, repository)

        let legacy = try JSONDecoder().decode(
            SourceRecord.self,
            from: Data(#"{"feedURL":"https://feeds.example/old.json"}"#.utf8))
        XCTAssertEqual(legacy.origin, .userAdded)
        XCTAssertNil(legacy.discoveryProvider)
        XCTAssertNil(legacy.discoveryReference)
    }

    func testCustomSourceNamePersistsAcrossRefreshMetadata() throws {
        let record = SourceRecord(
            feedURL: URL(string: "https://feeds.example/custom.json")!,
            displayName: "My feed",
            hasCustomDisplayName: true)
        let restored = try JSONDecoder().decode(
            SourceRecord.self,
            from: JSONEncoder().encode(record))
        XCTAssertEqual(restored.displayName, "My feed")
        XCTAssertTrue(restored.hasCustomDisplayName)
    }

    func testEqualSourceOrderRestoresWithDeterministicURLTieBreak() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("source-order-\\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sources.json")
        let records = [
            SourceRecord(feedURL: URL(string: "https://z.example/feed.json")!, sortOrder: 4),
            SourceRecord(feedURL: URL(string: "https://a.example/feed.json")!, sortOrder: 4),
            SourceRecord(feedURL: URL(string: "https://m.example/feed.json")!, sortOrder: 2),
        ]
        try JSONEncoder().encode(records).write(to: file)

        let store = SourceStore(
            client: SourceClient(cacheDirectory: directory.appendingPathComponent("cache", isDirectory: true)),
            fileURL: file)
        await store.load()

        XCTAssertEqual(
            store.records.map { $0.feedURL.host },
            ["m.example", "a.example", "z.example"])
    }

    func testMissingSourceFileInitializesDefaults() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "source-fresh-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sources.json")

        let store = SourceStore(client: SourceClient(), fileURL: file)
        await store.load()

        XCTAssertTrue(store.records.isEmpty)
        XCTAssertNil(store.persistenceError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(
            try JSONDecoder().decode(
                [SourceRecord].self,
                from: Data(contentsOf: file)), [])
    }

    func testRepositoryCreationEditingRemovalAndURLValidation() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("source-crud-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sources.json")
        let cache = directory.appendingPathComponent("cache", isDirectory: true)
        let store = SourceStore(
            client: SourceClient(http: ValidSourceHTTPClient(), cacheDirectory: cache),
            fileURL: file)
        await store.load()

        await store.addSource(url: URL(string: "file:///tmp/not-a-feed.json")!)
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertNotNil(store.importError)
        await store.addSource(url: URL(string: "http://sources.example/feed.json")!)
        XCTAssertTrue(store.records.isEmpty, "new sources require HTTPS")
        XCTAssertNotNil(store.importError)

        let originalURL = URL(string: "https://sources.example/feed.json")!
        await store.addSource(url: originalURL)
        XCTAssertEqual(store.records.map(\.feedURL), [originalURL])
        XCTAssertEqual(store.catalog.appCount, 1)
        XCTAssertNil(store.importError)
        XCTAssertNil(store.records.first?.lastError)

        await store.addSource(url: originalURL)
        XCTAssertEqual(store.records.count, 1)
        XCTAssertNotNil(store.importError, "duplicate repositories are rejected")

        store.toggleFavorite(id: originalURL)
        store.setEnabled(false, id: originalURL)
        let editedURL = URL(string: "https://sources.example/renamed.json")!
        let saved = await store.updateSource(
            id: originalURL, url: editedURL, displayName: "My Repository")
        XCTAssertTrue(saved)
        let edited = try XCTUnwrap(store.records.first)
        XCTAssertEqual(edited.feedURL, editedURL)
        XCTAssertEqual(edited.displayName, "My Repository")
        XCTAssertFalse(edited.isEnabled)
        XCTAssertTrue(edited.isFavorite)
        await store.refreshCatalogFromCache()
        XCTAssertEqual(store.catalog.appCount, 0)

        store.removeSource(id: editedURL)
        await store.refreshCatalogFromCache()
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(store.catalog.entries.isEmpty)
    }
}

private actor ValidSourceHTTPClient: HTTPClient {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        let body = Data(
            """
            {"name":"Feed","apps":[{"name":"Tool","bundleIdentifier":"org.example.tool","version":"1.0","downloadURL":"https://downloads.example/tool.ipa"}]}
            """.utf8)
        return (body, response)
    }

    func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
        throw URLError(.unsupportedURL)
    }

    func bytes(
        for request: URLRequest,
        limit: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        throw URLError(.unsupportedURL)
    }
}
