//
//  SmokeTests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

/// Launch smoke: the app must come up with its tab bar before any
/// deeper flows are exercised.
final class SmokeTests: XCTestCase {
    @MainActor
    func testLaunchShowsTabBar() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(
            app.tabBars.firstMatch.waitForExistence(timeout: 15),
            "root tab bar should be visible after launch")
    }

    @MainActor
    func testColdRelaunchAndFiveTabNavigation() {
        let app = XCUIApplication()
        app.launch()
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 20))
        XCTAssertEqual(tabBar.buttons.count, 5, "the primary navigation has exactly five tabs")
        XCTAssertFalse(tabBar.buttons["Settings"].exists, "Settings is presented from Profile, not as a tab")

        for name in ["Games", "Apps", "Library", "Search", "Today"] {
            let tab = tabBar.buttons[name]
            XCTAssertTrue(tab.waitForExistence(timeout: 10), "missing \(name) tab")
            tab.tap()
            XCTAssertTrue(tab.isSelected, "\(name) tab should become selected")
            XCTAssertTrue(app.buttons["sources.open"].exists, "\(name) should expose Sources")
            XCTAssertTrue(app.buttons["profile.open"].exists, "\(name) should expose Profile")
        }

        app.terminate()
        app.launch()
        XCTAssertTrue(
            app.tabBars.firstMatch.waitForExistence(timeout: 20),
            "root navigation should survive a cold relaunch")
    }
}
