//
//  DevicesFlowUITests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

/// Profile Hub routes to Settings and the Device Center through native sheets.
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

    @MainActor
    func testSettingsDoesNotOfferUnbackedLoopbackConfiguration() {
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

        XCTAssertFalse(app.buttons["Generate loopback VPN configuration"].exists)
        XCTAssertTrue(
            app.staticTexts["settings.install.transportUnavailable"].waitForExistence(timeout: 10),
            "Settings must not offer an incomplete WireGuard peer configuration")
    }

    @MainActor
    func testDeviceCenterOpensPairingManagementAndExplainsPortalLimit() {
        let app = XCUIApplication()
        app.launch()
        let today = app.tabBars.buttons["Today"]
        XCTAssertTrue(today.waitForExistence(timeout: 15))
        today.tap()
        let profile = app.buttons["profile.open"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        profile.tap()
        let deviceCenter = app.buttons["profile.row.devices"]
        XCTAssertTrue(deviceCenter.waitForExistence(timeout: 10))
        deviceCenter.tap()
        XCTAssertTrue(app.staticTexts["Pairing records"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Connection readiness"].waitForExistence(timeout: 10))
        XCTAssertTrue(
            app.staticTexts["Developer Portal registration is unavailable"]
                .waitForExistence(timeout: 10),
            "Device Center must distinguish local pairing from unsupported portal registration")
    }
}
