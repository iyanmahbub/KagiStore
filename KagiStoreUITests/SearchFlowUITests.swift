import XCTest

/// Store shelves are reachable — the surface search filters over.
final class SearchFlowUITests: XCTestCase {
    @MainActor
    func testStoreShelvesOpen() {
        let app = XCUIApplication()
        app.launch()
        let store = app.tabBars.buttons["Store"]
        XCTAssertTrue(store.waitForExistence(timeout: 15))
        store.tap()
        XCTAssertTrue(app.staticTexts["Apps"].waitForExistence(timeout: 10),
                      "Apps shelf should be visible on the Store tab")
    }
}
