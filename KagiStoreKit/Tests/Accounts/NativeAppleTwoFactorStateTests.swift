//
//  NativeAppleTwoFactorStateTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class NativeAppleTwoFactorStateTests: XCTestCase {
    func testRejectedCodeAllowsRetryButVerifiedChallengeCannotBeReused() {
        var state = NativeAppleTwoFactorStateMachine()
        XCTAssertEqual(state.phase, .awaitingCode)
        XCTAssertTrue(state.beginSubmission())
        XCTAssertEqual(state.phase, .submittingCode)
        XCTAssertTrue(state.markRejected())
        XCTAssertEqual(state.phase, .rejected)

        XCTAssertTrue(state.beginSubmission())
        XCTAssertTrue(state.markVerified())
        XCTAssertEqual(state.phase, .verified)
        XCTAssertFalse(state.beginSubmission())
        XCTAssertFalse(state.markRejected())
    }

    func testChallengeCannotBeCompletedWithoutSubmission() {
        var state = NativeAppleTwoFactorStateMachine()
        XCTAssertFalse(state.markVerified())
        XCTAssertFalse(state.markRejected())
        XCTAssertEqual(state.phase, .awaitingCode)
    }
}
