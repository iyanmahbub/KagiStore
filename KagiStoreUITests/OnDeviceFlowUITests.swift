//
//  OnDeviceFlowUITests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

/// Settings quick action reaches the on-device screen (Settings lives
/// in the Profile Hub since M2).
final class OnDeviceFlowUITests: XCTestCase {
    @MainActor
    func testOnDeviceOpensFromQuickActions() {
        let app = XCUIApplication()
        app.launch()
        let today = app.tabBars.buttons["Today"]
        XCTAssertTrue(today.waitForExistence(timeout: 15))
        today.tap()
        let profile = app.buttons["profile.open"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        profile.tap()
        let settings = app.buttons["profile.row.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let row = app.descendants(matching: .any)["quick.on-device"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(
            app.navigationBars["On-Device"]
                .waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["quick.on-device.unavailable"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["quick.on-device.export"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["quick.on-device.ota"].waitForExistence(timeout: 10))
    }
}
