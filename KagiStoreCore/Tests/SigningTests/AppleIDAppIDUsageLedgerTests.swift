// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class AppleIDAppIDUsageLedgerTests: XCTestCase {
    func testTracksUniqueAppIDCreationsWithinEachRollingWeek() throws {
        let defaults = try isolatedDefaults()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        for index in 0..<AppleIDAppIDUsageLedger.weeklyLimit {
            AppleIDAppIDUsageLedger.recordCreated(
                bundleIdentifier: "com.example.app\(index)",
                teamIdentifier: "TEAM123",
                createdAt: now.addingTimeInterval(TimeInterval(index) - 100),
                defaults: defaults
            )
        }
        // Reusing the same ID is not another creation event.
        AppleIDAppIDUsageLedger.recordCreated(
            bundleIdentifier: "COM.EXAMPLE.APP0",
            teamIdentifier: "team123",
            createdAt: now,
            defaults: defaults
        )

        let status = AppleIDAppIDUsageLedger.status(teamIdentifier: "TEAM123", now: now, defaults: defaults)
        XCTAssertEqual(status.used, AppleIDAppIDUsageLedger.weeklyLimit)
        XCTAssertEqual(status.remaining, 0)
        XCTAssertFalse(status.canCreateAppID)
        XCTAssertEqual(status.nextAvailableDate, now.addingTimeInterval(-100 + 7 * 24 * 60 * 60))
        XCTAssertEqual(AppleIDAppIDUsageLedger.status(teamIdentifier: "OTHER", now: now, defaults: defaults).used, 0)
        XCTAssertThrowsError(try AppleIDAppIDUsageLedger.requireCreationCapacity(
            teamIdentifier: "TEAM123",
            now: now,
            defaults: defaults
        )) { error in
            guard let usageError = error as? AppleIDAppIDUsageLedger.UsageError,
                  case .weeklyLimitReached = usageError else {
                return XCTFail("Expected a rolling weekly quota error.")
            }
        }
    }

    func testOldAppIDCreationEventsExpireAfterSevenDays() throws {
        let defaults = try isolatedDefaults()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        AppleIDAppIDUsageLedger.recordCreated(
            bundleIdentifier: "com.example.expired",
            teamIdentifier: "TEAM123",
            createdAt: now.addingTimeInterval(-7 * 24 * 60 * 60 - 1),
            defaults: defaults
        )

        let status = AppleIDAppIDUsageLedger.status(teamIdentifier: "TEAM123", now: now, defaults: defaults)
        XCTAssertEqual(status.used, 0)
        XCTAssertTrue(status.canCreateAppID)
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let suite = "AppleIDAppIDUsageLedgerTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }
}
