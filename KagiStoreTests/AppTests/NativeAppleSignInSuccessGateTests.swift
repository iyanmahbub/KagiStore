//
//  NativeAppleSignInSuccessGateTests.swift
//  KagiStoreTests
//
//  Copyright © 2027 KagiStore. All rights reserved.
//

import XCTest
@testable import KagiStore

final class NativeAppleSignInSuccessGateTests: XCTestCase {
    func testMatchingSessionWithoutErrorIsSuccessful() {
        XCTAssertTrue(
            NativeAppleSignInSuccessGate.didAuthenticate(
                requestedEmail: " User@example.com ",
                authenticatedEmail: "user@example.com",
                lastError: nil,
                verificationCodeRequired: false))
    }

    func testPendingTwoFactorIsNotMistakenForExistingSessionSuccess() {
        XCTAssertFalse(
            NativeAppleSignInSuccessGate.didAuthenticate(
                requestedEmail: "user@example.com",
                authenticatedEmail: "user@example.com",
                lastError: "Apple sent a verification code.",
                verificationCodeRequired: true))
    }

    func testFailedReauthenticationDoesNotReusePreviousSessionAsSuccess() {
        XCTAssertFalse(
            NativeAppleSignInSuccessGate.didAuthenticate(
                requestedEmail: "new@example.com",
                authenticatedEmail: "old@example.com",
                lastError: "Incorrect password.",
                verificationCodeRequired: false))
    }

    func testDifferentActiveAccountCannotCompleteRequestedSignIn() {
        XCTAssertFalse(
            NativeAppleSignInSuccessGate.didAuthenticate(
                requestedEmail: "new@example.com",
                authenticatedEmail: "old@example.com",
                lastError: nil,
                verificationCodeRequired: false))
    }
}
