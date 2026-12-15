// Copyright (c) KagiStore. All rights reserved.

import XCTest
@testable import KagiStoreNetwork

final class PairingActivityStateTests: XCTestCase {
    func testValidPairingVerificationLifecycle() throws {
        var state = try PairingActivityState(verificationCode: "004219")
        XCTAssertEqual(state.status, .waiting)
        try state.transition(to: .verifying)
        XCTAssertEqual(state.status, .verifying)
        try state.transition(to: .verified)
        XCTAssertTrue(state.status.isTerminal)
    }

    func testFailureAndCancellationAreTerminal() throws {
        var failed = try PairingActivityState(verificationCode: "123456")
        try failed.transition(to: .verifying)
        try failed.transition(to: .failed)
        XCTAssertThrowsError(try failed.transition(to: .verified))

        var cancelled = try PairingActivityState(verificationCode: "654321")
        try cancelled.transition(to: .cancelled)
        XCTAssertTrue(cancelled.status.isTerminal)
    }

    func testRejectsNonSixDigitCodesAndInvalidTransitions() throws {
        XCTAssertThrowsError(try PairingActivityState(verificationCode: "12345"))
        XCTAssertThrowsError(try PairingActivityState(verificationCode: "12a456"))
        var state = try PairingActivityState(verificationCode: "000001")
        XCTAssertThrowsError(try state.transition(to: .verified))
    }
}
