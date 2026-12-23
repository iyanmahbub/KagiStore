//
//  SourceHostRequestLimiterTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class SourceHostRequestLimiterTests: XCTestCase {
    func testGlobalRequestLimitQueuesWorkAcrossDifferentHosts() async throws {
        let limiter = SourceHostRequestLimiter(
            maximumConcurrentRequests: 1,
            maximumConcurrentPerHost: 1)
        try await limiter.acquire("first.example.test")

        let next = Task { try await limiter.acquire("second.example.test") }
        for _ in 0..<1_000 {
            if await limiter.queuedRequestCount(for: "second.example.test") == 1 { break }
            await Task.yield()
        }
        let queuedCount = await limiter.queuedRequestCount(for: "second.example.test")
        XCTAssertEqual(queuedCount, 1)

        await limiter.release("first.example.test")
        try await next.value
        let remainingQueuedCount = await limiter.queuedRequestCount(for: "second.example.test")
        XCTAssertEqual(remainingQueuedCount, 0)
        await limiter.release("second.example.test")
    }

    func testCancellingQueuedRequestFinishesWithoutWaitingForPermit() async throws {
        let limiter = SourceHostRequestLimiter(maximumConcurrentPerHost: 1)
        let host = "feeds.example.test"
        try await limiter.acquire(host)

        let waiter = Task { try await limiter.acquire(host) }

        for _ in 0..<1_000 {
            if await limiter.queuedRequestCount(for: host) == 1 { break }
            await Task.yield()
        }
        let queuedCount = await limiter.queuedRequestCount(for: host)
        XCTAssertEqual(queuedCount, 1)

        waiter.cancel()
        do {
            try await waiter.value
            XCTFail("Cancelled queued request must not acquire a permit")
            await limiter.release(host)
        } catch is CancellationError {
            // Expected: cancellation removes the queued continuation promptly.
        }
        let remainingQueuedCount = await limiter.queuedRequestCount(for: host)
        XCTAssertEqual(remainingQueuedCount, 0)

        // Cancellation must not consume or strand the permit when the current
        // request eventually finishes.
        await limiter.release(host)
        try await limiter.acquire(host)
        await limiter.release(host)
    }
}
