//
//  BootstrapStateTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Bootstrap lifecycle: healthy path forward, maintenance moves legal,
/// nothing else.
final class BootstrapStateTests: XCTestCase {
    func testHappyPathAdvancesInOrder() {
        let path = BootstrapState.happyPath
        XCTAssertEqual(path, [.install, .initialize, .validate])
        for (state, next) in zip(path, path.dropFirst()) {
            XCTAssertTrue(
                state.canTransition(to: next),
                "\(state.rawValue) should reach \(next.rawValue)")
        }
    }

    func testMaintenanceMovesFromValidated() {
        XCTAssertTrue(BootstrapState.validate.canTransition(to: .update))
        XCTAssertTrue(BootstrapState.validate.canTransition(to: .recover))
        XCTAssertTrue(BootstrapState.validate.canTransition(to: .remove))
        XCTAssertTrue(BootstrapState.update.canTransition(to: .validate))
        XCTAssertTrue(BootstrapState.recover.canTransition(to: .validate))
    }

    func testIllegalJumpsAreRefused() {
        XCTAssertFalse(
            BootstrapState.install.canTransition(to: .validate),
            "initialization cannot be skipped")
        XCTAssertFalse(BootstrapState.install.canTransition(to: .remove))
        XCTAssertFalse(BootstrapState.initialize.canTransition(to: .install))
        XCTAssertFalse(BootstrapState.remove.canTransition(to: .install))
    }
}
