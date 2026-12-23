//
//  SSRFSourceNetworkRegressionTests.swift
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

final class SSRFSourceNetworkRegressionTests: XCTestCase {
    func testGitHubDiscoveryUsesPinnedPublicDestinationAndParsesRealSearchData() async throws {
        let response = Data(#"{"items":[{"full_name":"Publisher/Feed","owner":{"login":"Publisher"},"description":"Source repo","stargazers_count":12,"archived":false}]}"#.utf8)
        let resolver = FixedPublicResolver(address: try PinnedIPAddress(numericAddress: "140.82.112.5"))
        let transactor = RecordingPinnedTransactor(replies: [.ok(response)])
        let http = SSRFProtectedHTTPClient(resolver: resolver, transactor: transactor)
        let client = SourceClient(http: http)

        let results = try await client.searchGitHubRepositories(query: "Publisher")

        XCTAssertEqual(results.map(\.repository.slug), ["Publisher/Feed"])
        let addresses = await transactor.connectedAddresses
        XCTAssertEqual(addresses, [try PinnedIPAddress(numericAddress: "140.82.112.5")])
        let requests = await transactor.requests
        XCTAssertEqual(requests.first?.url?.host, "api.github.com")
    }

    func testSourceRefreshUsesSamePinnedPolicyAndKeepsFeedParsing() async throws {
        let manifest = Data(#"{"id":"https://feed.example/source.json","name":"Pinned feed","apps":[{"bundleIdentifier":"org.example.pinned","name":"Pinned app","version":"1.0","downloadURL":"https://cdn.example/pinned.ipa"}]}"#.utf8)
        let resolver = FixedPublicResolver(address: try PinnedIPAddress(numericAddress: "93.184.216.34"))
        let transactor = RecordingPinnedTransactor(replies: [.ok(manifest)])
        let cache = FileManager.default.temporaryDirectory
            .appendingPathComponent("pinned-source-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let client = SourceClient(
            http: SSRFProtectedHTTPClient(resolver: resolver, transactor: transactor),
            cacheDirectory: cache)
        let record = SourceRecord(feedURL: URL(string: "https://feed.example/source.json")!)

        let result = try await client.fetchWithStatus(record, allowCacheFallback: false)

        XCTAssertEqual(result.source.name, "Pinned feed")
        XCTAssertEqual(result.source.apps.first?.bundleIdentifier, "org.example.pinned")
        XCTAssertFalse(result.usedCachedFallback)
        let addresses = await transactor.connectedAddresses
        XCTAssertEqual(addresses.count, 1)
        XCTAssertEqual(addresses[0], try PinnedIPAddress(numericAddress: "93.184.216.34"))
    }
}

private actor FixedPublicResolver: PublicDNSResolving {
    let address: PinnedIPAddress
    init(address: PinnedIPAddress) { self.address = address }
    func resolve(host: String) async throws -> [PinnedIPAddress] { [address] }
}

private actor RecordingPinnedTransactor: PinnedHTTPRequestTransacting {
    struct Reply: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        static func ok(_ body: Data) -> Reply {
            Reply(status: 200, headers: ["Content-Length": String(body.count)], body: body)
        }
    }

    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []
    private(set) var connectedAddresses: [PinnedIPAddress] = []

    init(replies: [Reply]) { self.replies = replies }

    func execute(
        request: URLRequest,
        address: PinnedIPAddress,
        maximumSize: Int64?,
        requireSuccessStatus: Bool,
        onBodyChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        requests.append(request)
        connectedAddresses.append(address)
        guard !replies.isEmpty, let url = request.url else {
            throw SSRFNetworkError.connectionFailure
        }
        let reply = replies.removeFirst()
        if !reply.body.isEmpty {
            onBodyChunk(reply.body, Int64(reply.body.count), Int64(reply.body.count))
        }
        return HTTPURLResponse(
            url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
            headerFields: reply.headers)!
    }
}
