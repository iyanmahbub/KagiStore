import XCTest

/// The Store tab exists and opens from the root tab bar.
final class StoreTests: XCTestCase {
    @MainActor
    func testTabOpens() {
        let app = XCUIApplication()
        app.launch()
        let tab = app.tabBars.buttons["Store"]
        XCTAssertTrue(tab.waitForExistence(timeout: 15),
                      "Store tab should be present")
        tab.tap()
        XCTAssertTrue(tab.isSelected)
    }
}
