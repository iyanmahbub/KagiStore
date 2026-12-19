import XCTest

/// Launch smoke: the app must come up with its tab bar before any
/// deeper flows are exercised.
final class SmokeTests: XCTestCase {
    @MainActor
    func testLaunchShowsTabBar() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(
            app.tabBars.firstMatch.waitForExistence(timeout: 15),
            "root tab bar should be visible after launch")
    }
}
