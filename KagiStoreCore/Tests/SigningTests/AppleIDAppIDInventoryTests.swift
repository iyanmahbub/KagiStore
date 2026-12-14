// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import XCTest

final class AppleIDAppIDInventoryTests: XCTestCase {
    func testInventoryMapsNestedBundlesAndSortsBySoonestExpiry() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-01T00:00:00Z"))
        let later = now.addingTimeInterval(30 * 86_400)
        let sooner = now.addingTimeInterval(7 * 86_400)
        let records = [
            AppleIDAppIDRecord(id: "late", identifier: "com.sample.app", name: "App", expirationDate: later),
            AppleIDAppIDRecord(id: "extension", identifier: "com.sample.app.widget", name: "Widget", expirationDate: sooner),
            AppleIDAppIDRecord(id: "unused", identifier: "com.unused.entry", name: "Unused", expirationDate: now)
        ]
        let apps = [
            AppleIDInstalledBundle(bundleIdentifier: "com.sample", displayName: "Parent"),
            AppleIDInstalledBundle(bundleIdentifier: "com.sample.app", displayName: "Sample App")
        ]

        let result = AppleIDAppIDInventory.map(records, to: apps, now: now)

        XCTAssertEqual(result.map(\.id), ["unused", "extension", "late"])
        XCTAssertEqual(result[1].owner?.displayName, "Sample App")
        XCTAssertEqual(result[1].daysUntilExpiry(at: now), 7)
        XCTAssertTrue(result[0].isUnused)
    }

    func testWeeklyQuotaTracksRollingCreationsInsteadOfActiveInventoryCount() throws {
        let suiteName = "AppleIDQuotaTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for index in 0..<3 {
            AppleIDAppIDUsageLedger.recordCreated(
                bundleIdentifier: "com.sample.\(index)",
                teamIdentifier: "TEAM123",
                createdAt: now,
                defaults: defaults
            )
        }

        let status = AppleIDAppIDUsageLedger.status(
            teamIdentifier: "TEAM123",
            now: now,
            defaults: defaults
        )
        XCTAssertEqual(status.used, 3)
        XCTAssertEqual(status.remaining, 7)
    }

    func testPortalParsingPreservesExactExpiryAndSkipsMalformedIdentifiers() {
        let records = AppleIDAppIDInventory.parsePortalRecords([
            ["appIdId": "id-1", "identifier": "com.sample.app", "name": "Sample", "expirationDate": "2026-02-03T04:05:06Z"],
            ["appIdId": "invalid", "name": "Missing identifier"]
        ])
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].id, "id-1")
        XCTAssertNotNil(records[0].expirationDate)
    }
}
