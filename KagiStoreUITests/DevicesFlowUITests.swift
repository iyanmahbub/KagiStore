import XCTest

/// Devices joins the Settings home once its panel lands; until then
/// the flow test pins that Settings opens and Home is present — the
/// surface the Devices entry will hang off.
final class DevicesFlowUITests: XCTestCase {
    @MainActor
    func testSettingsHomeIsPresent() {
        let app = XCUIApplication()
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(app.staticTexts["Home"].waitForExistence(timeout: 10),
                      "Settings Home section should be present")
    }
}
