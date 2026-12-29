//
//  SigningFailureRemedyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class SigningFailureRemedyTests: XCTestCase {
    func testARevokedCertificateGetsTheRenewalPath() {
        let guidance = SigningFailureRemedy.guidance(
            for: "The signing certificate has been revoked.")
        XCTAssertTrue(guidance?.contains("revoked") == true)
    }

    func testAnExpiredCredentialGetsTheRenewalPath() {
        XCTAssertNotNil(SigningFailureRemedy.guidance(for: "Provisioning profile expired."))
    }

    func testABadArchivePasswordSaysItIsNotTheAccountPassword() {
        let guidance = SigningFailureRemedy.guidance(for: "Incorrect password for archive.")
        XCTAssertTrue(guidance?.contains("not your Apple Account password") == true)
    }

    func testAProfileMismatchNamesTheBundleIdentifier() {
        let guidance = SigningFailureRemedy.guidance(
            for: "The profile does not cover com.example.app.")
        XCTAssertTrue(guidance?.contains("bundle identifier") == true)
    }

    func testAnUnrecognisedFailureGetsNoInventedAdvice() {
        XCTAssertNil(SigningFailureRemedy.guidance(for: "Something unexpected happened."))
    }

    func testMatchingIsCaseInsensitive() {
        XCTAssertEqual(
            SigningFailureRemedy.guidance(for: "CERTIFICATE REVOKED"),
            SigningFailureRemedy.guidance(for: "certificate revoked"))
    }
}
