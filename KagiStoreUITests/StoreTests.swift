//
//  StoreTests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

/// The Today tab exists and opens from the root tab bar.
final class StoreTests: XCTestCase {
    @MainActor
    func testTabOpens() {
        let app = XCUIApplication()
        app.launch()
        let tab = app.tabBars.buttons["Today"]
        XCTAssertTrue(
            tab.waitForExistence(timeout: 15),
            "Today tab should be present")
        tab.tap()
        XCTAssertTrue(tab.isSelected)
        XCTAssertTrue(app.staticTexts["store.root.today"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testTodayCollectionsShortcutOpensTheExistingManager() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Today"].waitForExistence(timeout: 15))
        let collections = app.buttons["store.shelf.collections"]
        XCTAssertTrue(collections.waitForExistence(timeout: 10))
        collections.tap()
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["store.root.today"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testLibraryRootKeepsDownloadsAndActionsAccessible() {
        let app = XCUIApplication()
        app.launch()
        let library = app.tabBars.buttons["Library"]
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        XCTAssertTrue(app.staticTexts["store.root.library"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["library.downloads"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["library.actions"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testGamesAndAppsKeepTheirOwnRootHeaders() {
        let app = XCUIApplication()
        app.launch()
        let games = app.tabBars.buttons["Games"]
        XCTAssertTrue(games.waitForExistence(timeout: 15))
        games.tap()
        XCTAssertTrue(app.staticTexts["store.root.games"].waitForExistence(timeout: 10))
        let apps = app.tabBars.buttons["Apps"]
        apps.tap()
        XCTAssertTrue(app.staticTexts["store.root.apps"].waitForExistence(timeout: 10))
    }
}
