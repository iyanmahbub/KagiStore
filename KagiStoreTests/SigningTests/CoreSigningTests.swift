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

    func testDeclaresTheCombinedCapabilitiesItCanNegotiate() {
        let signer = CoreSigner()
        XCTAssertTrue(signer.supports(.baseline))
        XCTAssertTrue(signer.supports(.tweakInjection))
        // The hybrid's public set is the union of its inner engines.
        // Standard is a controlled pre-execution fallback only; its deep
        // verifier is shared with Native, while injection remains Native-only.
        XCTAssertEqual(
            signer.capabilities,
            NativeSigner().capabilities.union(StandardSigner().capabilities))
        XCTAssertTrue(signer.supports(.deepVerification))
        XCTAssertTrue(StandardSigner().supports(.deepVerification))
    }

    func testDefaultSelectionPrefersCoreForInjection() throws {
        let picked = try SignerSelector()
            .select(required: [.tweakInjection], configuration: .init())
        XCTAssertEqual(picked.id, .core)
    }
}
