//
//  SearchFlowUITests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

/// The Apps tab hosts the store browse — the surface search filters
/// over — and opens from the root tab bar.
final class SearchFlowUITests: XCTestCase {
    @MainActor
    func testAppsBrowseOpens() {
        let app = XCUIApplication()
        app.launch()
        let apps = app.tabBars.buttons["Apps"]
        XCTAssertTrue(apps.waitForExistence(timeout: 15))
        apps.tap()
        XCTAssertTrue(
            app.staticTexts["store.root.apps"].waitForExistence(timeout: 10),
            "Apps browse should be visible on the Apps tab")
    }
}
