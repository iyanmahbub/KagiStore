//
//  BackgroundTaskBudgetTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Budget arithmetic against a fixed clock.
final class BackgroundTaskBudgetTests: XCTestCase {
    func testRemainingShrinksAndExpires() {
        let now = Date()
        let budget = BackgroundTaskBudget(totalSeconds: 30, now: now)
        XCTAssertEqual(budget.remaining(at: now), 30)
        XCTAssertEqual(
            budget.remaining(at: now.addingTimeInterval(10)),
            20, accuracy: 0.001)
        XCTAssertTrue(budget.isExpired(at: now.addingTimeInterval(31)))
        XCTAssertFalse(budget.isExpired(at: now))
    }

    func testWorkMustFitInsideRemainingTime() {
        let now = Date()
        let budget = BackgroundTaskBudget(totalSeconds: 10, now: now)
        XCTAssertTrue(budget.allows(workEstimate: 4, at: now))
        XCTAssertFalse(budget.allows(workEstimate: 11, at: now))
        XCTAssertFalse(
            budget.allows(
                workEstimate: 4,
                at: now.addingTimeInterval(8)))
        XCTAssertFalse(budget.allows(workEstimate: -1, at: now))
    }
}
