//
//  ProfileRefreshTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Expiry window drives refresh decisions.
final class ProfileRefreshTests: XCTestCase {
    func testNilExpiryNeverRefreshes() async {
        let engine = RefreshEngine(warningDays: 3, renewer: { $0 })
        let refreshes = await engine.shouldRefresh(expiry: nil)
        XCTAssertFalse(refreshes)
    }

    func testRefreshInsideAndOutsideTheWindow() async {
        let engine = RefreshEngine(warningDays: 3, renewer: { $0 })
        let now = Date()
        let farOut = await engine.shouldRefresh(
            expiry: now.addingTimeInterval(30 * 86_400), now: now)
        XCTAssertFalse(farOut, "a month of head start is not urgent")
        let inside = await engine.shouldRefresh(
            expiry: now.addingTimeInterval(86_400), now: now)
        XCTAssertTrue(inside, "one day out sits inside a three-day window")
        let expired = await engine.shouldRefresh(
            expiry: now.addingTimeInterval(-86_400), now: now)
        XCTAssertTrue(expired, "an expired profile always refreshes")
    }
}
