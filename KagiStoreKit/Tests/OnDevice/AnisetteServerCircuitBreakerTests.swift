//
//  AnisetteServerCircuitBreakerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
import XCTest
@testable import KagiStoreKit

final class AnisetteServerCircuitBreakerTests: XCTestCase {
    func testEndpointFailurePersistsAcrossBreakerInstancesAndSuccessClearsIt() async throws {
        let suite = "KagiStore.AnissetteCircuitBreaker.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let url = try XCTUnwrap(URL(string: "https://anisette.example.test"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = AnisetteServerCircuitBreaker(
            cooldown: 45, defaults: defaults, storageKey: "breaker.test")
        await first.recordFailure(
            AnisetteServerTransportError(urlErrorCode: URLError.timedOut.rawValue),
            for: url, now: now)

        let second = AnisetteServerCircuitBreaker(
            cooldown: 45, defaults: defaults, storageKey: "breaker.test")
        let remaining = await second.cooldownRemaining(for: url, now: now.addingTimeInterval(5))
        XCTAssertEqual(remaining, 40, accuracy: 0.001)

        await second.recordSuccess(for: url)
        let third = AnisetteServerCircuitBreaker(
            cooldown: 45, defaults: defaults, storageKey: "breaker.test")
        let cleared = await third.canAttempt(url, now: now.addingTimeInterval(6))
        XCTAssertTrue(cleared)
    }

    func testAppleServiceRefusalDoesNotMarkAnisetteEndpointUnavailable() async throws {
        let suite = "KagiStore.AnissetteCircuitBreaker.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let url = try XCTUnwrap(URL(string: "https://anisette.example.test"))
        let breaker = AnisetteServerCircuitBreaker(
            defaults: defaults, storageKey: "breaker.test")
        let appleBusy = AppleIDAuthenticationError(
            httpStatusCode: 503, grandSlamCode: nil, reason: "Apple service busy",
            origin: .appleService)
        await breaker.recordFailure(appleBusy, for: url)
        let canAttempt = await breaker.canAttempt(url)
        XCTAssertTrue(canAttempt)
    }

    func testAnisetteServerRejectionIsEligibleForCooldown() async throws {
        let suite = "KagiStore.AnissetteCircuitBreaker.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let url = try XCTUnwrap(URL(string: "https://anisette.example.test"))
        let breaker = AnisetteServerCircuitBreaker(
            defaults: defaults, storageKey: "breaker.test")
        let rejected = AppleIDAuthenticationError(
            httpStatusCode: 503, grandSlamCode: nil, reason: "Anisette endpoint busy",
            origin: .anisetteServer)
        await breaker.recordFailure(rejected, for: url)
        let remaining = await breaker.cooldownRemaining(for: url)
        XCTAssertGreaterThan(remaining, 0)
        XCTAssertLessThanOrEqual(remaining, 600)
    }

    func testNonTimeoutTransportFailureDoesNotOpenCircuit() async throws {
        let suite = "KagiStore.AnissetteCircuitBreaker.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let url = try XCTUnwrap(URL(string: "https://anisette.example.test"))
        let breaker = AnisetteServerCircuitBreaker(
            defaults: defaults, storageKey: "breaker.test")
        await breaker.recordFailure(
            AnisetteServerTransportError(urlErrorCode: URLError.unsupportedURL.rawValue),
            for: url)
        let canAttempt = await breaker.canAttempt(url)
        XCTAssertTrue(canAttempt)
    }

    func testExpiredPersistedCooldownIsDiscardedOnInitialization() async throws {
        let suite = "KagiStore.AnissetteCircuitBreaker.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let url = try XCTUnwrap(URL(string: "https://anisette.example.test"))
        let expired = AnisetteServerCircuitBreaker(
            cooldown: 10, defaults: defaults, storageKey: "breaker.test")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        await expired.recordFailure(
            AnisetteServerTransportError(urlErrorCode: URLError.timedOut.rawValue),
            for: url, now: now)
        let restored = AnisetteServerCircuitBreaker(
            cooldown: 10, defaults: defaults, storageKey: "breaker.test")
        let canAttempt = await restored.canAttempt(url, now: now.addingTimeInterval(11))
        XCTAssertTrue(canAttempt)
    }
}
