//
//  InjectionSigningTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

/// Injection routing: payload requests never reach a backend that
/// refuses them, and an impossible requirement fails closed.
final class InjectionSigningTests: XCTestCase {
    func testStandardIsSkippedForInjectionRequests() throws {
        // Core declares injection and walks first; Standard must not
        // be selected even though it precedes Native.
        let picked = try SignerSelector()
            .select(
                required: [.tweakInjection, .metadataEdits],
                configuration: .init())
        XCTAssertNotEqual(picked.id, .standard)
        XCTAssertTrue(picked.supports(.tweakInjection))
    }

    func testUnknownCapabilityFailsClosed() {
        XCTAssertThrowsError(
            try SignerSelector().select(
                required: [.deepVerification],
                configuration: SigningConfiguration(
                    selection: .standard,
                    allowFallback: false))
        )
    }

    func testPreferenceOrderIsCoreStandardNative() {
        XCTAssertEqual(
            SignerSelector.preferenceOrder,
            [.core, .standard, .native])
    }
}
