//
//  AutomationRuleTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Rules fire only when enabled and the trigger matches.
final class AutomationRuleTests: XCTestCase {
    func testEnabledRuleFiresOnItsTrigger() {
        let rule = AutomationRule(
            name: "nightly",
            trigger: .sourceRefreshed,
            action: .checkUpdates)
        XCTAssertTrue(rule.shouldFire(on: .sourceRefreshed))
        XCTAssertFalse(rule.shouldFire(on: .downloadFinished))
    }

    func testDisabledRuleNeverFires() {
        let rule = AutomationRule(
            name: "off", trigger: .appLaunched,
            action: .notify, isEnabled: false)
        XCTAssertFalse(rule.shouldFire(on: .appLaunched))
    }
}
