//
//  SourceDiscoveryManagementTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
import KagiStoreKit
@testable import KagiStore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@MainActor
final class SourceDiscoveryManagementTests: XCTestCase {
    func testAddRejectsIncompatibleFeedAndUnsafeMetadataWithoutPersisting() async throws {
        let fixtures = [
            #"{"name":"No package","apps":[{"bundleIdentifier":"org.example.noipa","name":"No package","versions":[{"version":"1.0","downloadURL":"https://cdn.example/readme.txt"}]}]}"#,
            #"{"name":"Unsafe icon","iconURL":"http://127.0.0.1/icon.png","apps":[{"bundleIdentifier":"org.example.unsafe","name":"Unsafe","versions":[{"version":"1.0","downloadURL":"https://cdn.example/app.ipa"}]}]}"#,
        ]
        for (index, fixture) in fixtures.enumerated() {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("source-validation-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let cache = directory.appendingPathComponent("cache", isDirectory: true)
            let file = directory.appendingPathComponent("sources.json")
            let store = SourceStore(
                client: SourceClient(
                    http: ManagementFixtureHTTPClient(body: Data(fixture.utf8)),
                    cacheDirectory: cache),
                fileURL: file)
            await store.load()

            await store.addSource(url: URL(string: "https://feeds.example/fixture-\(index).json")!)

            XCTAssertTrue(store.records.isEmpty)
            XCTAssertNotNil(store.importError)
            XCTAssertEqual(
                try JSONDecoder().decode([SourceRecord].self, from: Data(contentsOf: file)), [])
        }
    }

    func testGitHubRepositoryAndReleasesAPIResolveToOneIdentity() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("github-source-identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let body = Data(#"{"name":"Feed","apps":[{"bundleIdentifier":"org.example.app","name":"App","version":"1.0","downloadURL":"https://cdn.example/app.ipa"}]}"#.utf8)
        let store = SourceStore(
            client: SourceClient(
                http: ManagementFixtureHTTPClient(body: body),
                cacheDirectory: directory.appendingPathComponent("cache", isDirectory: true)),
            fileURL: directory.appendingPathComponent("sources.json"))
        await store.load()

        await store.addSource(url: URL(string: "https://github.com/Publisher/Feed")!)
        await store.addSource(url: URL(string: "https://api.github.com/repos/publisher/feed/releases")!)

        XCTAssertEqual(store.records.count, 1)
        XCTAssertEqual(store.records.first?.feedURL.host, "api.github.com")
        XCTAssertNotNil(store.importError)
    }

    func testBackupRestoreRejectsDuplicateNormalizedIdentitiesAtomically() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("source-backup-identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SourceStore(
            client: SourceClient(cacheDirectory: directory.appendingPathComponent("cache", isDirectory: true)),
            fileURL: directory.appendingPathComponent("sources.json"))
        await store.load()
        let duplicateRecords = [
            SourceRecord(feedURL: URL(string: "https://github.com/Publisher/Feed")!),
            SourceRecord(feedURL: URL(string: "https://api.github.com/repos/publisher/feed/releases")!),
        ]
        let backup = try JSONEncoder().encode(duplicateRecords)

        XCTAssertThrowsError(try store.restoreRecords(from: backup))
        XCTAssertTrue(store.records.isEmpty)
    }

    func testDuplicateFeedIdentityIgnoresHostCaseDefaultPortAndFragment() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("source-identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let body = Data(#"{"name":"Feed","apps":[{"bundleIdentifier":"org.example.app","name":"App","version":"1.0","downloadURL":"https://cdn.example/app.ipa"}]}"#.utf8)
        let store = SourceStore(
            client: SourceClient(
                http: ManagementFixtureHTTPClient(body: body),
                cacheDirectory: directory.appendingPathComponent("cache", isDirectory: true)),
            fileURL: directory.appendingPathComponent("sources.json"))
        await store.load()

        await store.addSource(url: URL(string: "https://Feeds.Example:443/feed.json#first")!)
        await store.addSource(url: URL(string: "https://feeds.example/feed.json#second")!)

        XCTAssertEqual(store.records.count, 1)
        XCTAssertEqual(store.records.first?.feedURL.absoluteString, "https://feeds.example/feed.json")
        XCTAssertEqual(store.records.first?.origin, .userAdded)
        XCTAssertNotNil(store.importError)
    }
}

private struct ManagementFixtureHTTPClient: HTTPClient {
    let body: Data

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"])
        else { throw URLError(.badURL) }
        return (body, response)
    }

    func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
        throw URLError(.unsupportedURL)
    }

    func bytes(
        for request: URLRequest, limit: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        throw URLError(.unsupportedURL)
    }
}
