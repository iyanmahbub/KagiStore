//
//  FilesWorkspaceUITests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

final class FilesWorkspaceUITests: XCTestCase {
    @MainActor
    func testWorkspaceExposesCreateImportAndFolderActions() {
        let app = XCUIApplication()
        app.launch()

        let today = app.tabBars.buttons["Today"]
        XCTAssertTrue(today.waitForExistence(timeout: 15))
        today.tap()
        let profile = app.buttons["profile.open"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        profile.tap()
        let tools = app.buttons["profile.row.tools"]
        XCTAssertTrue(tools.waitForExistence(timeout: 10))
        tools.tap()
        let files = app.buttons["Files"]
        XCTAssertTrue(files.waitForExistence(timeout: 10))
        files.tap()

        XCTAssertTrue(app.navigationBars["Files"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["New folder"].exists)
        XCTAssertTrue(app.buttons["Import into this folder"].exists)
        XCTAssertTrue(app.buttons["Import a folder"].exists)
    }
}
