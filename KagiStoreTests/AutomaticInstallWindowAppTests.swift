// Copyright (c) KagiStore. All rights reserved.

import Storage
import XCTest

final class AutomaticInstallWindowAppTests: XCTestCase {
    func testConfiguredOvernightWindowAllowsInstallationOnBothSidesOfMidnight() {
        let window = AutomaticInstallWindow(isEnabled: true, startHour: 23, endHour: 5)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        for (hour, expected) in [(22, false), (23, true), (0, true), (4, true), (5, false)] {
            let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: hour))!
            XCTAssertEqual(window.contains(date, calendar: calendar), expected, "hour=\(hour)")
        }
    }
}
