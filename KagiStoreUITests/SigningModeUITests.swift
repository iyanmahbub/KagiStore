//
//  SigningModeUITests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

/// Profile Hub -> Settings -> Signing Mode reaches the backend picker
/// surface (Settings retired its root tab in M2).
final class SigningModeUITests: XCTestCase {
    @MainActor
    func testSigningModeOpensFromSettings() {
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
        let row = app.descendants(matching: .any)["quick.signing"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(
            app.navigationBars["Signing Mode"]
                .waitForExistence(timeout: 10))

        let auto = app.buttons["signing.engine.auto"]
        XCTAssertTrue(auto.waitForExistence(timeout: 10))
        XCTAssertTrue(auto.isSelected)
        XCTAssertTrue(app.buttons["signing.engine.core"].exists)
        XCTAssertTrue(app.buttons["signing.engine.native"].exists)
        XCTAssertTrue(app.buttons["signing.engine.standard"].exists)
    }
}
