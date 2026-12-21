//
//  SigningModePersistenceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Signing Mode survives encode/decode, and configs written before
/// the key existed decode to Automatic — no silent mode flips.
final class SigningModePersistenceTests: XCTestCase {
    func testSigningModeRoundTrips() throws {
        var configuration = StoreConfiguration.default
        configuration.signingMode = .native
        let data = try JSONEncoder().encode(configuration)
        let decoded = try JSONDecoder().decode(
            StoreConfiguration.self,
            from: data)
        XCTAssertEqual(decoded.signingMode, .native)
        XCTAssertEqual(decoded, configuration)
    }

    func testLegacyDataWithoutTheKeyDecodesToAutomatic() throws {
        let legacy = Data(#"{"appearance":"dark"}"#.utf8)
        let decoded = try JSONDecoder().decode(
            StoreConfiguration.self,
            from: legacy)
        XCTAssertEqual(decoded.signingMode, .automatic)
        XCTAssertEqual(decoded.appearance, .dark)
    }
}
