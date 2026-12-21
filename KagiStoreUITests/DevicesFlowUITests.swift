//
//  DevicesFlowUITests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

/// Devices joins the Settings home once its panel lands; until then
/// the flow test pins that Settings opens from the Profile Hub and
/// Home is present — the surface the Devices entry will hang off.
final class DevicesFlowUITests: XCTestCase {
    @MainActor
    func testSettingsHomeIsPresent() {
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
        XCTAssertTrue(
            app.staticTexts["Home"].waitForExistence(timeout: 10),
            "Settings Home section should be present")
    }
}
