//
//  VerificationSigningTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

/// Verification capability routing: deep verification resolves only
/// to the backend that declares it.
final class VerificationSigningTests: XCTestCase {
    func testBaselineIsSatisfiedByEveryBackend() {
        for selection in SigningBackendSelection.allCases {
            XCTAssertTrue(
                selection.makeSigner().supports(.baseline),
                "\(selection.rawValue) must satisfy the baseline")
        }
    }

    func testDeepVerificationIsMandatoryForAllThreeEngines() {
        let deep = SigningBackendSelection.allCases.filter {
            $0.makeSigner().supports(.deepVerification)
        }
        XCTAssertEqual(deep, [.core, .standard, .native])
        XCTAssertTrue(SigningCapabilities.baseline.contains(.deepVerification))
    }

    func testStructuralAndDeepVerificationAreShared() {
        XCTAssertTrue(CoreSigner().supports(.structuralVerification))
        XCTAssertTrue(CoreSigner().supports(.deepVerification))
        XCTAssertTrue(StandardSigner().supports(.deepVerification))
    }
}
