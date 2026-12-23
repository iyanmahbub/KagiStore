//
//  LibraryTests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

/// The Library tab exists and opens from the root tab bar.
final class LibraryTests: XCTestCase {
    @MainActor
    func testTabOpens() {
        let app = XCUIApplication()
        app.launch()
        let tab = app.tabBars.buttons["Library"]
        XCTAssertTrue(
            tab.waitForExistence(timeout: 15),
            "Library tab should be present")
        tab.tap()
        XCTAssertTrue(tab.isSelected)
    }
}
