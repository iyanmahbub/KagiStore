//
//  AppLifecycleTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStore

/// Foreground activations notify once per debounced window.
final class AppLifecycleTests: XCTestCase {
    func testActivationNotifiesAndCounts() {
        var notified = 0
        let coordinator = AppLifecycleCoordinator { notified += 1 }
        let start = Date()
        coordinator.activate(at: start, debounce: 5)
        XCTAssertEqual(notified, 1)
        XCTAssertEqual(coordinator.activationCount, 1)
    }

    func testRapidReactivationIsDebounced() {
        var notified = 0
        let coordinator = AppLifecycleCoordinator { notified += 1 }
        let start = Date()
        coordinator.activate(at: start, debounce: 60)
        coordinator.activate(
            at: start.addingTimeInterval(1),
            debounce: 60)
        XCTAssertEqual(notified, 1, "second call inside the window is quiet")
        XCTAssertEqual(coordinator.activationCount, 2)
    }
}
