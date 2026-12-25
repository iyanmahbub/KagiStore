//
//  InstallationFlowUITests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

/// Settings quick action reaches the import surface the install flow
/// starts from (Settings lives in the Profile Hub since M2).
final class InstallationFlowUITests: XCTestCase {
    @MainActor
    func testImportOpensFromQuickActions() {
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
        let row = app.descendants(matching: .any)["quick.import"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(
            app.navigationBars["Import"]
                .waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["quick.import.choose"].waitForExistence(timeout: 10))
    }
}
