import XCTest

/// Settings quick action reaches the on-device screen.
final class OnDeviceFlowUITests: XCTestCase {
    @MainActor
    func testOnDeviceOpensFromQuickActions() {
        let app = XCUIApplication()
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let row = app.staticTexts["On-device install"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.navigationBars["On-Device"]
            .waitForExistence(timeout: 10))
    }
}
