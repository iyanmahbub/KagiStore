//
//  CoreSigningTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

/// Core backend contract: identity, capabilities, and the selection
/// behavior that routes requests to it.
final class CoreSigningTests: XCTestCase {
    func testIdentity() {
        let signer = CoreSigner()
        XCTAssertEqual(signer.id, .core)
        XCTAssertEqual(signer.displayName, "Core")
    }

    func testDeclaresTheNativeCapabilitiesItDelivers() {
        let signer = CoreSigner()
        XCTAssertTrue(signer.supports(.baseline))
        XCTAssertTrue(signer.supports(.tweakInjection))
        // The hybrid runs Native first, so it delivers Native's set —
        // deep re-parsing included — and falls back to Standard only
        // for requests Standard can serve.
        XCTAssertEqual(signer.capabilities, NativeSigner().capabilities)
        XCTAssertTrue(signer.supports(.deepVerification))
        XCTAssertFalse(StandardSigner().supports(.deepVerification))
    }

    func testAutomaticWalkPrefersCoreForInjection() throws {
        let picked = try SignerSelector()
            .select(required: [.tweakInjection], configuration: .init())
        XCTAssertEqual(picked.id, .core)
    }
}
