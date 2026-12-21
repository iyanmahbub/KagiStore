//
//  SettingsTests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

/// Settings retired its root tab (M2) and resolves through the
/// Profile Hub.
final class SettingsTests: XCTestCase {
    @MainActor
    func testSettingsOpenFromProfileHub() {
        let app = XCUIApplication()
        app.launch()
        let today = app.tabBars.buttons["Today"]
        XCTAssertTrue(
            today.waitForExistence(timeout: 15),
            "Today tab should be present")
        today.tap()
        let profile = app.buttons["profile.open"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        profile.tap()
        let row = app.buttons["profile.row.settings"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(
            app.staticTexts["Home"].waitForExistence(timeout: 10),
            "Settings Home section should be present")
    }
}
