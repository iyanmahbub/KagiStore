// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class ExpiryReminderPlannerTests: XCTestCase {
    func testPlansSixAndTwentyFourHourRemindersBeforeExpiry() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiration = now.addingTimeInterval(48 * 3_600)

        let reminders = ExpiryReminderPlanner.occurrences(expirationDate: expiration, now: now)

        XCTAssertEqual(reminders.map(\.hoursBeforeExpiry), [24, 6])
        XCTAssertEqual(reminders.map(\.fireDate), [
            expiration.addingTimeInterval(-24 * 3_600),
            expiration.addingTimeInterval(-6 * 3_600)
        ])
    }

    func testOmitsReminderTimesThatHaveAlreadyPassed() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiration = now.addingTimeInterval(12 * 3_600)

        let reminders = ExpiryReminderPlanner.occurrences(expirationDate: expiration, now: now)

        XCTAssertEqual(reminders.map(\.hoursBeforeExpiry), [6])
    }

    func testOmitsExpiredItemsAndExactNowTriggers() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        XCTAssertTrue(
            ExpiryReminderPlanner.occurrences(
                expirationDate: now.addingTimeInterval(-1),
                now: now
            ).isEmpty
        )
        XCTAssertTrue(ExpiryReminderPlanner.occurrences(expirationDate: now, now: now).isEmpty)

        let reminders = ExpiryReminderPlanner.occurrences(
            expirationDate: now.addingTimeInterval(24 * 3_600),
            now: now
        )
        XCTAssertEqual(reminders.map(\.hoursBeforeExpiry), [6])
    }
}
