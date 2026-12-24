//
//  StandardSigningTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

/// Standard backend contract: staged resign without injection, with the
/// same mandatory deep signature verification used by the other backends.
final class StandardSigningTests: XCTestCase {
    func testIdentity() {
        let signer = StandardSigner()
        XCTAssertEqual(signer.id, .standard)
        XCTAssertEqual(signer.displayName, "Standard")
    }

    func testDeclaresDeepVerificationButNotInjection() {
        let signer = StandardSigner()
        XCTAssertTrue(signer.supports(.baseline))
        XCTAssertTrue(signer.supports(.deepVerification))
        XCTAssertFalse(signer.supports(.tweakInjection))
    }

    func testExplicitStandardSatisfiesDeepVerificationWithoutFallback() throws {
        let configuration = SigningConfiguration(
            selection: .standard, allowFallback: false)
        let signer = try SignerSelector().select(
            required: [.deepVerification], configuration: configuration)
        XCTAssertEqual(signer.id, .standard)
    }

    func testExplicitStandardWithoutFallbackFailsClosedForInjection() {
        let configuration = SigningConfiguration(
            selection: .standard, allowFallback: false)
        XCTAssertThrowsError(
            try SignerSelector().select(
                required: [.tweakInjection],
                configuration: configuration)
        ) { error in
            guard case StoreError.noCompatibleSigner = error else {
                return XCTFail("expected noCompatibleSigner, got \(error)")
            }
        }
    }
}
