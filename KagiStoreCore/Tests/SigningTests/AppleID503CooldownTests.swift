// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import XCTest

final class AppleID503CooldownTests: XCTestCase {
    func test503StartsTenMinuteCooldownAndExpiresAtDeadline() async throws {
        let breaker = AnisetteServerCircuitBreaker(cooldown: 30)
        let endpoint = try XCTUnwrap(URL(string: "https://anisette.example.test"))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let busy = AppleIDAuthenticationError(httpStatusCode: 503, grandSlamCode: nil, reason: "service busy")

        await breaker.recordFailure(busy, for: endpoint, now: start)

        let blockedBeforeExpiry = await breaker.canAttempt(endpoint, now: start.addingTimeInterval(599))
        let initialRemaining = await breaker.cooldownRemaining(for: endpoint, now: start)
        let allowedAtExpiry = await breaker.canAttempt(endpoint, now: start.addingTimeInterval(600))
        XCTAssertFalse(blockedBeforeExpiry)
        XCTAssertEqual(initialRemaining, 600)
        XCTAssertTrue(allowedAtExpiry)
    }

    func testOrdinaryCooldownFailureStillUsesConfiguredDuration() async throws {
        let breaker = AnisetteServerCircuitBreaker(cooldown: 45)
        let endpoint = try XCTUnwrap(URL(string: "https://anisette.example.test"))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let unauthorized = AppleIDAuthenticationError(httpStatusCode: 401, grandSlamCode: nil, reason: nil)

        await breaker.recordFailure(unauthorized, for: endpoint, now: start)

        let remaining = await breaker.cooldownRemaining(for: endpoint, now: start)
        XCTAssertEqual(remaining, 45)
        await breaker.recordSuccess(for: endpoint)
        let allowedAfterSuccess = await breaker.canAttempt(endpoint, now: start)
        XCTAssertTrue(allowedAfterSuccess)
    }
}
