import XCTest

/// Settings quick action reaches the import surface the install flow
/// starts from.
final class InstallationFlowUITests: XCTestCase {
    @MainActor
    func testImportOpensFromQuickActions() {
        let app = XCUIApplication()
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let row = app.staticTexts["Import a package"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.navigationBars["Import"]
            .waitForExistence(timeout: 10))
    }
}
