//
//  NativeSigningTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

/// Native backend contract: the only signer that declares deep
/// verification, reached when a request demands it.
final class NativeSigningTests: XCTestCase {
    func testIdentity() {
        let signer = NativeSigner()
        XCTAssertEqual(signer.id, .native)
        XCTAssertEqual(signer.displayName, "Native")
    }

    func testDeclaresEveryCapabilityIncludingDeepVerification() {
        let signer = NativeSigner()
        XCTAssertTrue(signer.supports(.baseline))
        XCTAssertTrue(signer.supports(.tweakInjection))
        XCTAssertTrue(signer.supports(.deepVerification))
    }

    func testDeepVerificationRequestResolvesToTheHybrid() throws {
        // The hybrid declares deep verification because it runs the
        // Native flow first; it must still be a signer that serves it.
        let picked = try SignerSelector()
            .select(required: [.deepVerification], configuration: .init())
        XCTAssertEqual(picked.id, .core)
        XCTAssertTrue(picked.supports(.deepVerification))
    }
}
