//
//  ConfigurationTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class ConfigurationTests: XCTestCase {
    // MARK: - Configuration store

    func testFileConfigurationRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-config-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let store = FileConfigurationStore(fileURL: url)
        var configuration = StoreConfiguration.default
        configuration.appearance = .dark
        configuration.refreshPolicy = .aggressive
        configuration.preferredChannel = .ota
        configuration.allowsCellularDownloads = true
        configuration.refreshWarningDays = 7
        configuration.anisetteServerURL = URL(string: "https://anisette.example.test")
        configuration.automaticallySignPackages = true
        configuration.expiryRecheckOnActive = false
        configuration.useNovaDNSDynamic = true
        configuration.allowSigningFallback = false
        let preset = SigningPreset(
            name: "Native strict", selection: .native,
            allowFallback: false, verifyAfterSigning: true)
        configuration.signingPresets = [preset]
        configuration.activeSigningPresetID = preset.id
        configuration.signingIdentityReferencesByBundleIdentifier = [
            "org.example.app": String(repeating: "a", count: 64)
        ]

        try store.save(configuration)
        let loaded = try store.load()
        XCTAssertEqual(loaded, configuration)
    }

    func testMissingFileLoadsDefaults() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-absent-\(UUID().uuidString).json")
        let store = FileConfigurationStore(fileURL: url)
        XCTAssertEqual(try store.load(), .default)
    }

    func testOlderConfigurationDefaultsAutomaticSigningToOff() throws {
        let data = Data(#"{"appearance":"dark","retainsSignedPackages":true}"#.utf8)
        let configuration = try JSONDecoder().decode(StoreConfiguration.self, from: data)
        XCTAssertEqual(configuration.appearance, .dark)
        XCTAssertTrue(configuration.retainsSignedPackages)
        XCTAssertFalse(configuration.automaticallySignPackages)
        XCTAssertTrue(configuration.expiryRecheckOnActive)
        XCTAssertFalse(configuration.useNovaDNSDynamic)
        XCTAssertFalse(configuration.allowSigningFallback)
        XCTAssertTrue(configuration.signingPresets.isEmpty)
        XCTAssertTrue(configuration.signingIdentityReferencesByBundleIdentifier.isEmpty)
    }

    func testHistoricalAutomaticSigningBackendMigratesToAuto() throws {
        let data = Data(#"{"signingMode":"automatic"}"#.utf8)
        let configuration = try JSONDecoder().decode(StoreConfiguration.self, from: data)
        XCTAssertEqual(configuration.signingMode, .auto)
    }

    func testUnknownPersistedSigningBackendFallsBackWithoutDroppingOtherSettings() throws {
        let data = Data(#"{"appearance":"dark","signingMode":"removedBackend","allowSigningFallback":false}"#.utf8)
        let configuration = try JSONDecoder().decode(StoreConfiguration.self, from: data)
        XCTAssertEqual(configuration.appearance, .dark)
        XCTAssertEqual(configuration.signingMode, .auto)
        XCTAssertFalse(configuration.allowSigningFallback)
    }

    func testMalformedPerAppIdentityPinsAreDiscardedWithoutDroppingOtherSettings() throws {
        let data = Data(
            """
            {"appearance":"dark","signingIdentityReferencesByBundleIdentifier":{
              "org.example.valid":"\(String(repeating: "A", count: 64))",
              "not-a-bundle-id":"\(String(repeating: "b", count: 64))",
              "org.example.bad-reference":"not-a-certificate-fingerprint"
            }}
            """.utf8)

        let configuration = try JSONDecoder().decode(StoreConfiguration.self, from: data)

        XCTAssertEqual(configuration.appearance, .dark)
        XCTAssertEqual(
            configuration.signingIdentityReferencesByBundleIdentifier,
            ["org.example.valid": String(repeating: "a", count: 64)])
    }

    func testRemoteConfigurationSchemaKeepsSharedValuesAndDefaultsLocalSigningFields() throws {
        // The remote schema has the common settings but no signing fallback
        // or preset keys. Those omitted keys must not make the whole file fail.
        let data = Data(#"{"appearance":"dark","signingMode":"standard","automaticallySignPackages":false}"#.utf8)

        let configuration = try JSONDecoder().decode(StoreConfiguration.self, from: data)

        XCTAssertEqual(configuration.appearance, .dark)
        XCTAssertEqual(configuration.signingMode, .standard)
        XCTAssertFalse(configuration.allowSigningFallback)
        XCTAssertNil(configuration.activeSigningPresetID)
        XCTAssertTrue(configuration.signingPresets.isEmpty)
        XCTAssertFalse(configuration.automaticallySignPackages)
    }

    func testDefaultConfigurationIsSane() {
        let configuration = StoreConfiguration.default
        XCTAssertEqual(configuration.appearance, .system)
        XCTAssertEqual(configuration.refreshPolicy, .automatic)
        // OTA handoff is the channel this build can actually deliver with; a
        // default pointing at an unimplemented transport blocked first installs.
        XCTAssertEqual(configuration.preferredChannel, .ota)
        XCTAssertEqual(configuration.signingMode, .auto)
        XCTAssertFalse(configuration.allowsCellularDownloads)
        XCTAssertTrue(configuration.verifiesDownloads)
        XCTAssertNil(configuration.anisetteServerURL)
        XCTAssertNil(configuration.accountRelayURL)
        XCTAssertGreaterThanOrEqual(configuration.refreshWarningDays, 1)
        XCTAssertFalse(
            configuration.automaticallySignPackages,
            "automatic signing is opt-in")
    }

    // MARK: - Credential vault

    func testInMemoryVaultBasics() throws {
        let vault = InMemoryCredentialVault()
        XCTAssertFalse(vault.contains("secret"))
        XCTAssertThrowsError(try vault.read(forKey: "secret"))

        try vault.store(Data("value".utf8), forKey: "secret")
        XCTAssertTrue(vault.contains("secret"))
        XCTAssertEqual(try vault.read(forKey: "secret"), Data("value".utf8))

        try vault.store(string: "json-blob", forKey: "index")
        XCTAssertEqual(try vault.readString(forKey: "index"), "json-blob")

        try vault.delete(forKey: "secret")
        XCTAssertFalse(vault.contains("secret"))
        XCTAssertThrowsError(try vault.read(forKey: "secret"))
    }

    // MARK: - Store errors

    func testStoreErrorUserFacingCopy() {
        let offline = StoreError.networkUnavailable("host unreachable")
        XCTAssertFalse(offline.localizedDescription.isEmpty)
        XCTAssertNotNil(offline.recoverySuggestion)

        let decoding = StoreError.decodingFailed("missing key 'apps'")
        XCTAssertTrue(decoding.localizedDescription.contains("missing key 'apps'"))

        XCTAssertNotNil(
            StoreError.httpStatus(
                code: 404,
                url: "https://example.invalid/apps"
            ).localizedDescription)
        XCTAssertNotNil(StoreError.cancelled.localizedDescription)
        XCTAssertTrue(StoreError.responseTooLarge(limit: 1024).recoverySuggestion?.contains("source feed") == true)
    }

    // MARK: - Expiry-driven refresh defaults

    func testRefreshWarningDaysIsPositive() {
        XCTAssertGreaterThanOrEqual(StoreConfiguration.default.refreshWarningDays, 1)
        XCTAssertLessThanOrEqual(StoreConfiguration.default.refreshWarningDays, 30)
    }
}
