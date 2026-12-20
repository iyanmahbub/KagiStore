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
        XCTAssertTrue(app.navigationBars["Apps"].waitForExistence(timeout: 10),
                      "Apps browse should be visible on the Apps tab")
        XCTAssertTrue(app.textFields["Search apps and developers"]
            .waitForExistence(timeout: 5),
            "Apps browse should expose its inline search field")
    }
}
