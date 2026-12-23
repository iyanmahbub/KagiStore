//
//  SourceClientConcurrencyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class SourceClientConcurrencyTests: XCTestCase {
    func testDefaultBoundedHTTPClientRefusesAnOversizedBody() async throws {
        let transport = CountingSourceHTTPClient()
        let request = URLRequest(url: URL(string: "https://bounded.test/feed.json")!)

        do {
            _ = try await transport.data(for: request, maximumSize: 1)
            XCTFail("Expected an oversized response to be rejected")
        } catch StoreError.responseTooLarge(let limit) {
            XCTAssertEqual(limit, 1)
        }
    }

    func testConcurrentFetchesForSameFeedShareOneNetworkRequest() async throws {
        let transport = CountingSourceHTTPClient()
        let cache = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let client = SourceClient(http: transport, cacheDirectory: cache)
        let record = SourceRecord(feedURL: URL(string: "https://coalesce.test/feed.json")!)

        async let first = client.fetch(record)
        async let second = client.fetch(record)
        let (firstSource, secondSource) = try await (first, second)

        XCTAssertEqual(firstSource.name, "Coalesced")
        XCTAssertEqual(secondSource.name, "Coalesced")
        let requestCount = await transport.requestCount
        XCTAssertEqual(requestCount, 1)
    }

    func testOfflineFallbackIsExplicitAndRetainsLastAcceptedFeed() async throws {
        let cache = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let transport = OfflineAfterFirstFetchHTTPClient()
        let client = SourceClient(http: transport, cacheDirectory: cache)
        let record = SourceRecord(feedURL: URL(string: "https://offline.test/feed.json")!)

        let fresh = try await client.fetchWithStatus(record)
        let fallback = try await client.fetchWithStatus(record)

        XCTAssertFalse(fresh.usedCachedFallback)
        XCTAssertTrue(fallback.usedCachedFallback)
        XCTAssertEqual(fallback.source.name, "Last accepted")
    }
}

private actor CountingSourceHTTPClient: HTTPClient {
    private(set) var requestCount = 0
    private let body = Data("{\"name\":\"Coalesced\",\"apps\":[]}".utf8)

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requestCount += 1
        try await Task.sleep(for: .milliseconds(40))
        guard let url = request.url else { throw URLError(.badURL) }
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (body, response)
    }

    func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
        guard let url = request.url else { throw URLError(.badURL) }
        return HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
    }

    func bytes(
        for request: URLRequest,
        limit: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        throw URLError(.unsupportedURL)
    }
}

private actor OfflineAfterFirstFetchHTTPClient: HTTPClient {
    private var requestCount = 0

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requestCount += 1
        if requestCount > 1 { throw URLError(.notConnectedToInternet) }
        guard let url = request.url else { throw URLError(.badURL) }
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (Data("{\"name\":\"Last accepted\",\"apps\":[]}".utf8), response)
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
