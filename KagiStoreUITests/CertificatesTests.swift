//
//  CertificatesTests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

/// Certificates retired its root tab (M2) and resolves through the
/// Profile Hub.
final class CertificatesTests: XCTestCase {
    @MainActor
    func testCertificatesOpenFromProfileHub() {
        let app = XCUIApplication()
        app.launch()
        let today = app.tabBars.buttons["Today"]
        XCTAssertTrue(today.waitForExistence(timeout: 15))
        today.tap()
        let profile = app.buttons["profile.open"]
        XCTAssertTrue(
            profile.waitForExistence(timeout: 10),
            "Profile button should be on the Today bar")
        profile.tap()
        let row = app.buttons["profile.row.certificates"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.navigationBars["Certificates"].waitForExistence(timeout: 10))
    }
}
