//
//  SourceRefreshScheduleTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class SourceRefreshScheduleTests: XCTestCase {
    func testManualPolicyNeverRefreshesAutomatically() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertFalse(
            SourceRefreshSchedule.isDue(
                policy: .manual, lastChecked: nil, now: now))
        XCTAssertFalse(
            SourceRefreshSchedule.isDue(
                policy: .manual, lastChecked: now.addingTimeInterval(-100_000), now: now))
    }

    func testAutomaticPolicyChecksNewSourcesAndThenOncePerDay() {
        let now = Date(timeIntervalSince1970: 100_000)
        XCTAssertTrue(
            SourceRefreshSchedule.isDue(
                policy: .automatic, lastChecked: nil, now: now))
        XCTAssertFalse(
            SourceRefreshSchedule.isDue(
                policy: .automatic,
                lastChecked: now.addingTimeInterval(-86_399), now: now))
        XCTAssertTrue(
            SourceRefreshSchedule.isDue(
                policy: .automatic,
                lastChecked: now.addingTimeInterval(-86_400), now: now))
    }

    func testAggressivePolicyUsesFifteenMinuteCadence() {
        let now = Date(timeIntervalSince1970: 100_000)
        XCTAssertFalse(
            SourceRefreshSchedule.isDue(
                policy: .aggressive,
                lastChecked: now.addingTimeInterval(-899), now: now))
        XCTAssertTrue(
            SourceRefreshSchedule.isDue(
                policy: .aggressive,
                lastChecked: now.addingTimeInterval(-900), now: now))
    }

    func testClockMovingBackwardsDoesNotMakeSourceDue() {
        let now = Date(timeIntervalSince1970: 100_000)
        XCTAssertFalse(
            SourceRefreshSchedule.isDue(
                policy: .aggressive,
                lastChecked: now.addingTimeInterval(1), now: now))
    }
}
