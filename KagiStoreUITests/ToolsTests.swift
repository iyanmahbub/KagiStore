import XCTest

/// The Tools tab exists and opens from the root tab bar.
final class ToolsTests: XCTestCase {
    @MainActor
    func testTabOpens() {
        let app = XCUIApplication()
        app.launch()
        let tab = app.tabBars.buttons["Tools"]
        XCTAssertTrue(tab.waitForExistence(timeout: 15),
                      "Tools tab should be present")
        tab.tap()
        XCTAssertTrue(tab.isSelected)
    }
}
