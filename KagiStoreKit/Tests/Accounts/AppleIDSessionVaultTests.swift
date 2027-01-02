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
        try vault.setSelectedTeamIdentifier("ZXCVBN1234", for: secondIdentifier)
        try vault.setActive(secondIdentifier)
        XCTAssertEqual(vault.activeIdentifier(), secondIdentifier)
        try vault.remove(for: secondIdentifier)
        XCTAssertNil(try vault.selectedTeamIdentifier(for: secondIdentifier))
        XCTAssertEqual(vault.activeIdentifier(), identifier, "removing the selected account selects a remaining saved session")

        try vault.remove(for: identifier)
        XCTAssertThrowsError(try vault.load(for: identifier))
        XCTAssertNil(vault.activeIdentifier())
        XCTAssertTrue(vault.loadAll().isEmpty)
    }
    func testFailedIndexUpdatePreservesPreviouslySavedNativeSession() throws {
        let backing = InMemoryCredentialVault()
        let failingVault = IndexWriteFailingCredentialVault(backing: backing)
        let vault = AppleIDSessionVault(vault: failingVault)
        let identifier = try AppleIDAccountIdentifier(adsid: "transactional-adsid")
        let credentials = try AppleIDGrandSlamCredentials(
            accountIdentifier: identifier,
            idmsToken: "transactional-idms",
            sessionKey: Data(repeating: 0x41, count: 32),
            sessionCookie: Data("transactional-cookie".utf8))
        let portal = try AppleDeveloperPortalCredentials(
            accountIdentifier: identifier,
            developerToken: "transactional-portal-token")
        let original = try AppleIDNativeSession(
            email: "transactional@example.test",
            grandSlamCredentials: credentials,
            portalCredentials: portal,
            serviceURL: URL(string: "https://gsa.apple.com/grandslam/GsService2")!,
            sessionHeaders: ["scnt": "original"],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        try vault.save(original)

        let replacement = try AppleIDNativeSession(
            email: "transactional@example.test",
            grandSlamCredentials: credentials,
            portalCredentials: portal,
            serviceURL: URL(string: "https://gsa.apple.com/grandslam/GsService2")!,
            sessionHeaders: ["scnt": "replacement"],
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
        failingVault.failIndexWrites = true

        XCTAssertThrowsError(try vault.save(replacement))
        XCTAssertEqual(try vault.load(for: identifier), original)
    }

    func testTeamSelectionIsValidatedAndScopedToEachNativeAccount() throws {
        let vault = AppleIDSessionVault(vault: InMemoryCredentialVault())
        let first = try Self.nativeSession(adsid: "team-owner-one", email: "first@example.test")
        let second = try Self.nativeSession(adsid: "team-owner-two", email: "second@example.test")
        let firstIdentifier = first.grandSlamCredentials.accountIdentifier
        let secondIdentifier = second.grandSlamCredentials.accountIdentifier
        try vault.save(first)
        try vault.save(second)

        try vault.setSelectedTeamIdentifier(" abcdef1234 ", for: firstIdentifier)
        XCTAssertEqual(try vault.selectedTeamIdentifier(for: firstIdentifier), "ABCDEF1234")
        XCTAssertNil(try vault.selectedTeamIdentifier(for: secondIdentifier))
        XCTAssertThrowsError(try vault.setSelectedTeamIdentifier("TEAM-123", for: secondIdentifier))

        try vault.setSelectedTeamIdentifier("ZXCVBN1234", for: secondIdentifier)
        XCTAssertEqual(try vault.selectedTeamIdentifier(for: secondIdentifier), "ZXCVBN1234")
        try vault.setSelectedTeamIdentifier(nil, for: firstIdentifier)
        XCTAssertNil(try vault.selectedTeamIdentifier(for: firstIdentifier))
        XCTAssertEqual(try vault.selectedTeamIdentifier(for: secondIdentifier), "ZXCVBN1234")
        XCTAssertThrowsError(
            try vault.setSelectedTeamIdentifier("ZXCVBN1234", for: AppleIDAccountIdentifier(adsid: "not-saved")))
    }

    private static func nativeSession(adsid: String, email: String) throws -> AppleIDNativeSession {
        let identifier = try AppleIDAccountIdentifier(adsid: adsid)
        return try AppleIDNativeSession(
            email: email,
            grandSlamCredentials: try AppleIDGrandSlamCredentials(
                accountIdentifier: identifier,
                idmsToken: "idms-\(adsid)",
                sessionKey: Data(repeating: 0x5A, count: 32),
                sessionCookie: Data("cookie-\(adsid)".utf8)),
            portalCredentials: try AppleDeveloperPortalCredentials(
                accountIdentifier: identifier,
                developerToken: "portal-\(adsid)"),
            serviceURL: URL(string: "https://gsa.apple.com/grandslam/GsService2")!,
            sessionHeaders: [:])
    }
}

private final class IndexWriteFailingCredentialVault: CredentialVault, @unchecked Sendable {
    private let backing: InMemoryCredentialVault
    var failIndexWrites = false

    init(backing: InMemoryCredentialVault) {
        self.backing = backing
    }

    func store(_ secret: Data, forKey key: String) throws {
        if failIndexWrites && key == "appleid.native-session.index.v1" {
            throw VaultError.accessDenied
        }
        try backing.store(secret, forKey: key)
    }

    func read(forKey key: String) throws -> Data {
        try backing.read(forKey: key)
    }

    func delete(forKey key: String) throws {
        try backing.delete(forKey: key)
    }

    func contains(_ key: String) -> Bool {
        backing.contains(key)
    }
}
