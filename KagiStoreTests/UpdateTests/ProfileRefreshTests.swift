import XCTest
@testable import KagiStoreKit

/// Expiry window drives refresh decisions.
final class ProfileRefreshTests: XCTestCase {
    func testNilExpiryNeverRefreshes() {
        let engine = RefreshEngine(warningDays: 3, renewer: { $0 })
        XCTAssertFalse(engine.shouldRefresh(expiry: nil))
    }

    func testRefreshInsideAndOutsideTheWindow() {
        let engine = RefreshEngine(warningDays: 3, renewer: { $0 })
        let now = Date()
        XCTAssertFalse(engine.shouldRefresh(
            expiry: now.addingTimeInterval(30 * 86_400), now: now))
        XCTAssertTrue(engine.shouldRefresh(
            expiry: now.addingTimeInterval(86_400), now: now))
        XCTAssertTrue(engine.shouldRefresh(
            expiry: now.addingTimeInterval(-86_400), now: now))
    }
}
