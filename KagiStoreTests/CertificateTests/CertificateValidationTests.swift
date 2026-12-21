//
//  CertificateValidationTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Revocation states are raw-value stable — dependents persist them.
final class CertificateValidationTests: XCTestCase {
    func testRevocationStateRawValuesAreStable() {
        XCTAssertEqual(RevocationStatus.State.valid.rawValue, "valid")
        XCTAssertEqual(RevocationStatus.State.revoked.rawValue, "revoked")
        XCTAssertNotEqual(
            RevocationStatus.State.valid,
            RevocationStatus.State.revoked)
    }

    func testRevocationStatusIsEquatable() {
        // Pin `checkedAt`: the default stamps Date(), which would make
        // two otherwise-identical statuses differ.
        let checkedAt = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(
            RevocationStatus(state: .valid, checkedAt: checkedAt),
            RevocationStatus(state: .valid, checkedAt: checkedAt))
    }
}
