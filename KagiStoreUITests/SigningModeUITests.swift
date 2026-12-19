import XCTest

/// Settings -> Signing Mode reaches the backend picker surface.
final class SigningModeUITests: XCTestCase {
    @MainActor
    func testSigningModeOpensFromSettings() {
        let app = XCUIApplication()
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let row = app.staticTexts["Signing Mode"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.navigationBars["Signing Mode"]
            .waitForExistence(timeout: 10))
    }
}
