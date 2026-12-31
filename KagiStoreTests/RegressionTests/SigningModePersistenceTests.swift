//
//  SigningModePersistenceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Signing Mode survives encode/decode, and configs written before
/// the key existed decode to Auto, the historical automatic preference.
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

    func testDefaultSigningModeIsAuto() {
        XCTAssertEqual(StoreConfiguration.default.signingMode, .auto)
    }

    func testLegacyDataWithoutTheKeyDecodesToAuto() throws {
        let legacy = Data(#"{"appearance":"dark"}"#.utf8)
        let decoded = try JSONDecoder().decode(
            StoreConfiguration.self,
            from: legacy)
        XCTAssertEqual(decoded.signingMode, .auto)
        XCTAssertFalse(decoded.allowSigningFallback)
        XCTAssertEqual(decoded.appearance, .dark)
    }

    func testLegacyAutomaticValueMigratesToAuto() throws {
        let legacy = Data(#"{"signingMode":"automatic","allowSigningFallback":true}"#.utf8)
        let decoded = try JSONDecoder().decode(StoreConfiguration.self, from: legacy)
        XCTAssertEqual(decoded.signingMode, .auto)
        XCTAssertTrue(decoded.allowSigningFallback)
        XCTAssertEqual(SigningBackendSelection.allCases, [.auto, .core, .standard, .native])
        let encoded = try JSONEncoder().encode(decoded)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("\"automatic\""))
    }
}
