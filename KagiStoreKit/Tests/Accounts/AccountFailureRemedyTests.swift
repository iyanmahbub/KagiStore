//
//  AccountFailureRemedyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class AccountFailureRemedyTests: XCTestCase {
    func testAnUnreachableAnisetteServerPointsAtTheEndpointList() {
        let guidance = AccountFailureRemedy.guidance(for: "The Anisette server did not answer.")
        XCTAssertTrue(guidance?.contains("Anisette server") == true)
    }

    func testATwoFactorRejectionExplainsCodeExpiry() {
        let guidance = AccountFailureRemedy.guidance(
            for: "Two-factor authentication failed: the verification code is invalid.")
        XCTAssertTrue(guidance?.contains("six-digit") == true)
    }

    func testAnAppSpecificPasswordIsAnsweredWithTheCodePath() {
        let guidance = AccountFailureRemedy.guidance(for: "App-specific password rejected.")
        XCTAssertTrue(guidance?.contains("six-digit code") == true)
    }

    func testAnUnusablePairingRecordNamesBothRoutes() {
        let guidance = AccountFailureRemedy.guidance(for: "The pairing record is not valid.")
        XCTAssertTrue(guidance?.contains("OTA") == true)
    }

    func testAnUnknownFailureGetsNoInventedAdvice() {
        XCTAssertNil(AccountFailureRemedy.guidance(for: "Something else went wrong."))
    }

    func testNoRemedySuggestsSendingCredentialsElsewhere() {
        let samples = [
            "anisette", "two-factor", "incorrect", "session", "pairing", "keychain",
            "storage limit", "camera", "network",
        ]
        for sample in samples {
            guard let guidance = AccountFailureRemedy.guidance(for: sample) else {
                return XCTFail("no guidance for \(sample)")
            }
            for forbidden in ["upload", "send your password", "email", "paste", "pastebin"] {
                XCTAssertFalse(
                    guidance.lowercased().contains(forbidden),
                    "\(sample) suggested \(forbidden)")
            }
        }
    }
}
