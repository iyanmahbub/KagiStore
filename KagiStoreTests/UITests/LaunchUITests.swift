// Copyright (c) KagiStore. All rights reserved.

import XCTest

@MainActor
final class LaunchUITests: XCTestCase {
    func testApplicationLaunches() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.exists)
    }
}
