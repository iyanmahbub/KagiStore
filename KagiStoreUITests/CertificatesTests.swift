import XCTest

/// The Certificates tab exists and opens from the root tab bar.
final class CertificatesTests: XCTestCase {
    @MainActor
    func testTabOpens() {
        let app = XCUIApplication()
        app.launch()
        let tab = app.tabBars.buttons["Certificates"]
        XCTAssertTrue(tab.waitForExistence(timeout: 15),
                      "Certificates tab should be present")
        tab.tap()
        XCTAssertTrue(tab.isSelected)
    }
}
