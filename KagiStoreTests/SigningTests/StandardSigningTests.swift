//
//  StandardSigningTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

/// Standard backend contract: staged resign without injection or
/// deep verification, and fail-closed selection when asked for more.
final class StandardSigningTests: XCTestCase {
    func testIdentity() {
        let signer = StandardSigner()
        XCTAssertEqual(signer.id, .standard)
        XCTAssertEqual(signer.displayName, "Standard")
    }

    func testNeverDeclaresInjectionOrDeepVerification() {
        let signer = StandardSigner()
        XCTAssertTrue(signer.supports(.baseline))
        XCTAssertFalse(signer.supports(.tweakInjection))
        XCTAssertFalse(signer.supports(.deepVerification))
    }

    func testExplicitStandardWithoutFallbackFailsClosed() {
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
