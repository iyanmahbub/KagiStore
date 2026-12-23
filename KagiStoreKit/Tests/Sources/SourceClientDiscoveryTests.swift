//
//  SourceClientDiscoveryTests.swift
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

final class SourceClientDiscoveryTests: XCTestCase {
    func testGitHubSearchDecodesBoundedUntrustedRepositoryMetadata() async throws {
        let body = Data(#"{"items":[{"full_name":"Publisher/Feed","owner":{"login":"Publisher"},"description":"Community feed","topics":["altstore"],"stargazers_count":17,"updated_at":"2026-10-10T10:00:00Z","archived":false}]}"#.utf8)
        let client = SourceClient(http: DiscoveryResponseHTTPClient(status: 200, body: body))
        let results = try await client.searchGitHubRepositories(query: "feed")
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].repository.slug, "Publisher/Feed")
        XCTAssertEqual(results[0].summary, "Community feed")
        XCTAssertEqual(results[0].stars, 17)
        XCTAssertEqual(results[0].topics, ["altstore"])
        XCTAssertEqual(results[0].releasesURL.absoluteString, "https://api.github.com/repos/Publisher/Feed/releases")
    }

    func testGitHubSearchFailsClosedForMalformedResponseAndRateLimit() async {
        let malformed = SourceClient(http: DiscoveryResponseHTTPClient(status: 200, body: Data("not-json".utf8)))
        do {
            _ = try await malformed.searchGitHubRepositories(query: "feed")
            XCTFail("Malformed search response must not become empty or fake results")
        } catch {
            XCTAssertEqual(error as? SourceDiscoveryError, .malformedCatalog)
        }

        let limited = SourceClient(http: DiscoveryResponseHTTPClient(status: 403, body: Data()))
        do {
            _ = try await limited.searchGitHubRepositories(query: "feed")
            XCTFail("Rate limits must be reported as unavailable")
        } catch {
            XCTAssertEqual(error as? SourceDiscoveryError, .catalogUnavailable)
        }
    }

    func testGitHubSearchRejectsControlCharactersAndOversizedQuery() async {
        let client = SourceClient(http: DiscoveryResponseHTTPClient(status: 200, body: Data(#"{"items":[]}"#.utf8)))
        for query in ["bad\nquery", String(repeating: "x", count: 101)] {
            do {
                _ = try await client.searchGitHubRepositories(query: query)
                XCTFail("Invalid queries must not be sent")
            } catch {
                XCTAssertEqual(error as? SourceDiscoveryError, .invalidQuery)
            }
        }
    }
}

private struct DiscoveryResponseHTTPClient: HTTPClient {
    let status: Int
    let body: Data

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1",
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
