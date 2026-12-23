//
//  SigningIdentityPreferenceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class SigningIdentityPreferenceTests: XCTestCase {
    func testPerAppIdentityPinPersistsAndCanBeExplicitlyCleared() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("signing-identity-pins-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let configurationStore = FileConfigurationStore(fileURL: fileURL)
        let settings = SettingsStore(
            configuration: .default,
            configurationStore: configurationStore)
        let reference = String(repeating: "a", count: 64)

        try settings.setPinnedSigningIdentityReference(
            reference, for: "org.example.app")

        XCTAssertEqual(
            settings.pinnedSigningIdentityReference(for: "org.example.app"),
            reference)
        XCTAssertEqual(
            try configurationStore.load()
                .signingIdentityReferencesByBundleIdentifier["org.example.app"],
            reference)

        try settings.setPinnedSigningIdentityReference(nil, for: "org.example.app")

        XCTAssertNil(settings.pinnedSigningIdentityReference(for: "org.example.app"))
        XCTAssertTrue(
            try configurationStore.load()
                .signingIdentityReferencesByBundleIdentifier.isEmpty)
    }

    func testPinRejectsInvalidBundleAndNonFingerprintReferenceWithoutMutation() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("signing-identity-invalid-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let settings = SettingsStore(
            configuration: .default,
            configurationStore: FileConfigurationStore(fileURL: fileURL))

        XCTAssertThrowsError(try settings.setPinnedSigningIdentityReference(
            String(repeating: "a", count: 64), for: "org..example"))
        XCTAssertThrowsError(try settings.setPinnedSigningIdentityReference(
            "display label", for: "org.example.app"))
        XCTAssertTrue(
            settings.configuration.signingIdentityReferencesByBundleIdentifier.isEmpty)
    }
}
