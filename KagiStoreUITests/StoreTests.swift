import XCTest

/// The Today tab exists and opens from the root tab bar.
final class StoreTests: XCTestCase {
    @MainActor
    func testTabOpens() {
        let app = XCUIApplication()
        app.launch()
        let tab = app.tabBars.buttons["Today"]
        XCTAssertTrue(tab.waitForExistence(timeout: 15),
                      "Today tab should be present")
        tab.tap()
        XCTAssertTrue(tab.isSelected)
    }
}
