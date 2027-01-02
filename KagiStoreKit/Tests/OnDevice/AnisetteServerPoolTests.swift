//
//  AnisetteServerPoolTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class AnisetteServerPoolTests: XCTestCase {
    func testIdentityFailoverPolicyMatchesQuillBounds() {
        XCTAssertEqual(AnisetteServerFailoverPolicy.maximumIdentityAttempts, 6)
        XCTAssertEqual(AnisetteServerFailoverPolicy.maximumAlternateAttempts, 5)
        XCTAssertEqual(AnisetteServerFailoverPolicy.maximumDuration, .seconds(75))
    }

    func testOrdersHealthyEndpointsByLatencyAndSkipsSlowAndDuplicateEntries() throws {
        let fastest = try XCTUnwrap(URL(string: "https://fast.example.test"))
        let next = try XCTUnwrap(URL(string: "https://next.example.test"))
        let slow = try XCTUnwrap(URL(string: "https://slow.example.test"))
        let pool = AnisetteServerPool(maximumProbeLatencyMilliseconds: 1_000)
        let results = [
            AnisetteServerProbeResult(endpoint: slow, latencyMilliseconds: 1_400, outcome: .tooSlow),
            AnisetteServerProbeResult(endpoint: next, latencyMilliseconds: 240, outcome: .healthy),
            AnisetteServerProbeResult(endpoint: fastest, latencyMilliseconds: 80, outcome: .healthy),
            AnisetteServerProbeResult(endpoint: fastest, latencyMilliseconds: 80, outcome: .healthy),
        ]

        XCTAssertEqual(pool.orderedHealthyEndpoints(from: results), [fastest, next])
    }

    func testCandidateLimitAppliesAfterOrdering() throws {
        let urls = try (0..<4).map { index in
            try XCTUnwrap(URL(string: "https://server-\(index).example.test"))
        }
        let results = urls.enumerated().map { index, endpoint in
            AnisetteServerProbeResult(
                endpoint: endpoint,
                latencyMilliseconds: 400 - index * 100,
                outcome: .healthy)
        }
        let pool = AnisetteServerPool(
            maximumProbeLatencyMilliseconds: 1_000,
            maximumCandidateCount: 2)

        XCTAssertEqual(pool.orderedHealthyEndpoints(from: results), [urls[3], urls[2]])
    }
}
