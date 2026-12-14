// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class AnisetteServerPoolTests: XCTestCase {
    func testFastestHealthyEndpointsLeadAndDeadOrSlowServersAreSkipped() throws {
        let fast = try XCTUnwrap(URL(string: "https://fast.example.test"))
        let next = try XCTUnwrap(URL(string: "https://next.example.test"))
        let slow = try XCTUnwrap(URL(string: "https://slow.example.test"))
        let dead = try XCTUnwrap(URL(string: "https://dead.example.test"))
        let pool = AnisetteServerPool(maximumProbeLatencyMilliseconds: 1_000)
        let results = [
            AnisetteServerProbeResult(endpoint: slow, latencyMilliseconds: 1_400, outcome: .tooSlow),
            AnisetteServerProbeResult(endpoint: dead, latencyMilliseconds: nil, outcome: .unhealthy),
            AnisetteServerProbeResult(endpoint: next, latencyMilliseconds: 240, outcome: .healthy),
            AnisetteServerProbeResult(endpoint: fast, latencyMilliseconds: 80, outcome: .healthy),
            AnisetteServerProbeResult(endpoint: fast, latencyMilliseconds: 80, outcome: .healthy)
        ]

        XCTAssertEqual(pool.orderedHealthyEndpoints(from: results), [fast, next])
    }

    func testCandidateLimitIsAppliedAfterLatencyOrdering() throws {
        let urls = try (0..<4).map { index in
            try XCTUnwrap(URL(string: "https://server-\(index).example.test"))
        }
        let results = urls.enumerated().map { index, endpoint in
            AnisetteServerProbeResult(endpoint: endpoint, latencyMilliseconds: 400 - index * 100, outcome: .healthy)
        }
        let pool = AnisetteServerPool(maximumProbeLatencyMilliseconds: 1_000, maximumCandidateCount: 2)

        XCTAssertEqual(pool.orderedHealthyEndpoints(from: results), [urls[3], urls[2]])
    }

    func testGeneratorProbesCustomEndpointsBeforeReturningCandidates() async throws {
        let slow = try XCTUnwrap(URL(string: "https://slow.example.test"))
        let fast = try XCTUnwrap(URL(string: "https://fast.example.test"))
        let generator = AnisetteGenerator(
            requestTimeout: 3,
            transport: { request in
                guard let url = request.url else { throw URLError(.badURL) }
                if url.host == "slow.example.test" {
                    try await Task.sleep(for: .milliseconds(80))
                }
                let payload = url.host == "dead.example.test"
                    ? Data("{}".utf8)
                    : Data("{\"client_info\":\"client\",\"user_agent\":\"agent\"}".utf8)
                let status = url.host == "dead.example.test" ? 503 : 200
                let response = try XCTUnwrap(HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: nil,
                    headerFields: nil
                ))
                return (payload, response)
            }
        )

        let candidates = await generator.rankedServerCandidates(
            forSelection: slow.absoluteString,
            additionalEndpoints: [fast, try XCTUnwrap(URL(string: "https://dead.example.test"))]
        )

        XCTAssertEqual(candidates.first, fast)
        XCTAssertFalse(candidates.contains(try XCTUnwrap(URL(string: "https://dead.example.test"))))
    }
}
