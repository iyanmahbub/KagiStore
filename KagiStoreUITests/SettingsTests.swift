import XCTest

/// The Settings tab exists and opens from the root tab bar.
final class SettingsTests: XCTestCase {
    @MainActor
    func testTabOpens() {
        let app = XCUIApplication()
        app.launch()
        let tab = app.tabBars.buttons["Settings"]
        XCTAssertTrue(tab.waitForExistence(timeout: 15),
                      "Settings tab should be present")
        tab.tap()
        XCTAssertTrue(tab.isSelected)
    }
}
