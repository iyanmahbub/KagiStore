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

    func testDeepVerificationComesFromNativeAndItsHybrid() {
        // Deep re-parsing is Native's capability; Core declares it
        // because the hybrid delivers it by running Native first.
        let deep = SigningBackendSelection.allCases.filter {
            $0 != .automatic && $0.makeSigner().supports(.deepVerification)
        }
        XCTAssertEqual(deep, [.core, .native])
    }

    func testStructuralVerificationIsWidespreadButNotUniversalClaim() {
        // Structural post-sign checks are baseline; Standard never
        // claims more than it runs. The distinction keeps selection
        // honest.
        XCTAssertTrue(CoreSigner().supports(.structuralVerification))
        XCTAssertTrue(CoreSigner().supports(.deepVerification))
        XCTAssertFalse(StandardSigner().supports(.deepVerification))
    }
}
