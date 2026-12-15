// Copyright (c) KagiStore. All rights reserved.

import Storage
import XCTest

final class AutomaticInstallWindowTests: XCTestCase {
    func testOvernightWindowWrapsAcrossMidnight() {
        XCTAssertFalse(AutomaticInstallWindow.contains(hour: 22, startHour: 23, endHour: 5))
        XCTAssertTrue(AutomaticInstallWindow.contains(hour: 23, startHour: 23, endHour: 5))
        XCTAssertTrue(AutomaticInstallWindow.contains(hour: 0, startHour: 23, endHour: 5))
        XCTAssertTrue(AutomaticInstallWindow.contains(hour: 4, startHour: 23, endHour: 5))
        XCTAssertFalse(AutomaticInstallWindow.contains(hour: 5, startHour: 23, endHour: 5))
    }

    func testDisabledWindowAlwaysAllowsAutomaticInstallation() {
        XCTAssertTrue(AutomaticInstallWindow().contains(Date(timeIntervalSince1970: 0)))
    }
}
