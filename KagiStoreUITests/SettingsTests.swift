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
    func testProfileHubContainsSettingsAndSources() {
        let app = XCUIApplication()
        app.launch()
        let today = app.tabBars.buttons["Today"]
        XCTAssertTrue(today.waitForExistence(timeout: 15))
        today.tap()
        let profile = app.buttons["profile.open"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        profile.tap()

        let settings = app.buttons["profile.row.settings"]
        let sources = app.buttons["profile.row.sources"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        XCTAssertTrue(sources.waitForExistence(timeout: 10))
        sources.tap()
        XCTAssertTrue(app.navigationBars["Sources"].waitForExistence(timeout: 10))
        let done = app.buttons["sources.close"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(app.staticTexts["Home"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testQuickActivityOpensTheExistingHistory() {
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
        let activity = app.descendants(matching: .any)["quick.activity"]
        XCTAssertTrue(activity.waitForExistence(timeout: 10))
        activity.tap()
        XCTAssertTrue(app.staticTexts["Downloads"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Clear"].waitForExistence(timeout: 10))
    }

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

    @MainActor
    func testProfileHubCanBePresentedAndDismissedRepeatedly() {
        let app = XCUIApplication()
        app.launch()

        let today = app.tabBars.buttons["Today"]
        XCTAssertTrue(today.waitForExistence(timeout: 15))
        today.tap()

        let profile = app.buttons["profile.open"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))

        for _ in 0..<3 {
            profile.tap()
            XCTAssertTrue(
                app.navigationBars["Account"].waitForExistence(timeout: 10),
                "Profile Hub should present without losing its environment")
            let close = app.buttons["profile.close"]
            XCTAssertTrue(close.waitForExistence(timeout: 10))
            close.tap()
            XCTAssertTrue(
                app.navigationBars["Account"].waitForNonExistence(timeout: 10),
                "Profile Hub should dismiss cleanly")
        }

        profile.tap()
        let settings = app.buttons["profile.row.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(
            app.staticTexts["Home"].waitForExistence(timeout: 10),
            "A Profile Hub destination should still receive its shared stores")
    }
    @MainActor
    func testSettingsCategoryOpensItsOwnDetailPage() {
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

        let appearance = app.buttons["settings.category.Appearance"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 10))
        appearance.tap()

        XCTAssertTrue(
            app.navigationBars["Appearance"].waitForExistence(timeout: 10),
            "Appearance should open as a separate Settings detail page"
        )
        XCTAssertTrue(app.staticTexts["Theme, font & tint"].exists)
    }

}
