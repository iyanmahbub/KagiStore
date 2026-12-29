//
//  AppleIDSessionVaultTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class AppleIDSessionVaultTests: XCTestCase {
    func testNativeSessionRoundTripsThroughItsOwnVaultNamespace() throws {
        let keychain = InMemoryCredentialVault()
        let vault = AppleIDSessionVault(vault: keychain)
        let identifier = try AppleIDAccountIdentifier(adsid: "native-adsid-12345")
        let grandSlam = try AppleIDGrandSlamCredentials(
            accountIdentifier: identifier,
            idmsToken: "apple-idms-token",
            sessionKey: Data(repeating: 0x35, count: 32),
            sessionCookie: Data("session-cookie".utf8))
        let portal = try AppleDeveloperPortalCredentials(
            accountIdentifier: identifier,
            developerToken: "apple-xcode-token")
        let session = try AppleIDNativeSession(
            email: "native@example.test",
            grandSlamCredentials: grandSlam,
            portalCredentials: portal,
            serviceURL: URL(string: "https://gsa.apple.com/grandslam/GsService2")!,
            sessionHeaders: ["scnt": "csrf", "Authorization": "not-persisted"])

        try vault.save(session)
        let restored = try vault.load(for: identifier)
        XCTAssertEqual(restored, session)
        XCTAssertEqual(vault.loadAll(), [session])
        XCTAssertEqual(restored.sessionHeaders, ["scnt": "csrf"])
        XCTAssertNil(vault.activeIdentifier())
        XCTAssertThrowsError(try vault.setActive(try AppleIDAccountIdentifier(adsid: "missing-account")))
        try vault.setActive(identifier)
        XCTAssertEqual(vault.activeIdentifier(), identifier)

        let relaySession = AccountSession(
            appleIDEmail: "native@example.test", teams: [],
            sessionToken: "provider-relay-session-token",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000))
        let encoded = try JSONEncoder().encode(restored)
        let serialized = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(serialized.contains(relaySession.sessionToken))
        XCTAssertFalse(keychain.contains(relaySession.sessionToken))

        let secondIdentifier = try AppleIDAccountIdentifier(adsid: "native-adsid-67890")
        let secondGrandSlam = try AppleIDGrandSlamCredentials(
            accountIdentifier: secondIdentifier,
            idmsToken: "second-apple-idms-token",
            sessionKey: Data(repeating: 0x57, count: 32),
            sessionCookie: Data("second-session-cookie".utf8))
        let secondPortal = try AppleDeveloperPortalCredentials(
            accountIdentifier: secondIdentifier,
            developerToken: "second-apple-xcode-token")
        let secondSession = try AppleIDNativeSession(
            email: "second@example.test",
            grandSlamCredentials: secondGrandSlam,
            portalCredentials: secondPortal,
            serviceURL: URL(string: "https://gsa.apple.com/grandslam/GsService2")!,
            sessionHeaders: [:])
        try vault.save(secondSession)
        try vault.setActive(secondIdentifier)
        XCTAssertEqual(vault.activeIdentifier(), secondIdentifier)
        try vault.remove(for: secondIdentifier)
        XCTAssertEqual(vault.activeIdentifier(), identifier, "removing the selected account selects a remaining saved session")

        try vault.remove(for: identifier)
        XCTAssertThrowsError(try vault.load(for: identifier))
        XCTAssertNil(vault.activeIdentifier())
        XCTAssertTrue(vault.loadAll().isEmpty)
    }
}
