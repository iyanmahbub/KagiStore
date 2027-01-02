//
//  NativeAppleAccountAuthorizerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class NativeAppleAccountAuthorizerTests: XCTestCase {
    func testAppleIdentityAndPortalCredentialsRemainDistinctFromRelaySessionToken() throws {
        let adsid = try AppleIDAccountIdentifier(adsid: "apple-adsid")
        let grandSlam = try AppleIDGrandSlamCredentials(
            accountIdentifier: adsid,
            idmsToken: "apple-idms-token",
            sessionKey: Data(repeating: 0x11, count: 32),
            sessionCookie: Data([0x22]))
        let portal = try AppleDeveloperPortalCredentials(
            accountIdentifier: adsid,
            developerToken: "apple-xcode-token",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000))
        let relaySession = AccountSession(
            appleIDEmail: "user@example.test",
            teams: [],
            sessionToken: "opaque-relay-session",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000))

        XCTAssertEqual(grandSlam.accountIdentifier.adsid, "apple-adsid")
        XCTAssertEqual(grandSlam.idmsToken, "apple-idms-token")
        XCTAssertEqual(portal.accountIdentifier.adsid, "apple-adsid")
        XCTAssertEqual(portal.developerToken, "apple-xcode-token")
        XCTAssertEqual(relaySession.sessionToken, "opaque-relay-session")
        XCTAssertFalse(String(describing: grandSlam).contains("apple-idms-token"))
        XCTAssertFalse(String(reflecting: portal).contains("apple-xcode-token"))
        XCTAssertFalse(String(describing: adsid).contains("apple-adsid"))
    }

    func testGrandSlamRemoteRevocationFailsClosedWithoutAnAppleContract() async throws {
        let account = try AppleIDAccountIdentifier(adsid: "revocation-test-account")
        let grandSlam = try AppleIDGrandSlamCredentials(
            accountIdentifier: account,
            idmsToken: "idms-token",
            sessionKey: Data(repeating: 0x31, count: 32),
            sessionCookie: Data([0x41]))
        let portal = try AppleDeveloperPortalCredentials(
            accountIdentifier: account,
            developerToken: "developer-token")
        let session = try AppleIDNativeSession(
            email: "revocation@example.test",
            grandSlamCredentials: grandSlam,
            portalCredentials: portal,
            serviceURL: URL(string: "https://gsa.apple.com")!,
            sessionHeaders: [:])
        let authorizer = GrandSlamNativeAppleAccountAuthorizer(vault: InMemoryCredentialVault())
        do {
            try await authorizer.revokeSessionRemotely(session)
            XCTFail("GrandSlam remote revocation must not claim success without a supported Apple contract")
        } catch let error as AppleIDServiceError {
            XCTAssertEqual(error, .remoteRevocationUnavailable)
        }
    }

    func testTwoFactorChallengeExpiresAtFiveMinuteBoundary() {
        let created = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(
            AppleIDTwoFactorChallengePolicy.isExpired(
                createdAt: created,
                now: created.addingTimeInterval(AppleIDTwoFactorChallengePolicy.lifetime - 1)))
        XCTAssertTrue(
            AppleIDTwoFactorChallengePolicy.isExpired(
                createdAt: created,
                now: created.addingTimeInterval(AppleIDTwoFactorChallengePolicy.lifetime)))
    }

    func testTwoFactorChallengeCapacityIsBounded() {
        XCTAssertEqual(AppleIDTwoFactorChallengePolicy.maximumPendingCount, 4)
        XCTAssertGreaterThan(AppleIDTwoFactorChallengePolicy.lifetime, 0)
    }

    func testPortalTokenExpiryIsHonoredOnlyWhenAppleProvidedIt() throws {
        let unknown = try AppleDeveloperPortalCredentials(
            accountIdentifier: AppleIDAccountIdentifier(adsid: "unknown-expiry"),
            developerToken: "opaque-token")
        XCTAssertFalse(unknown.isExpired(at: Date(timeIntervalSince1970: 9_999_999_999)))

        let expired = try AppleDeveloperPortalCredentials(
            accountIdentifier: AppleIDAccountIdentifier(adsid: "known-expiry"),
            developerToken: "opaque-token",
            expiresAt: Date(timeIntervalSince1970: 1_000))
        XCTAssertTrue(expired.isExpired(at: Date(timeIntervalSince1970: 1_001)))
        XCTAssertFalse(expired.isExpired(at: Date(timeIntervalSince1970: 999)))
    }

    func testJWTExpiryParserAcceptsBase64URLPayloadsAndRejectsMalformedClaims() {
        let payload = Data("{\"exp\":2000000000}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(
            GrandSlamNativeAppleAccountAuthorizer.expiration(from: "header.\(payload).signature"),
            Date(timeIntervalSince1970: 2_000_000_000))
        XCTAssertNil(GrandSlamNativeAppleAccountAuthorizer.expiration(from: "not-a-jwt"))
        XCTAssertNil(GrandSlamNativeAppleAccountAuthorizer.expiration(from: "a.eyJleHAiOiJub3QtYS1udW1iZXIifQ.c"))
    }

    func testAppleIdentityAndPortalTokensRejectHeaderInjection() throws {
        XCTAssertThrowsError(try AppleIDAccountIdentifier(adsid: "adsid\r\nAuthorization: forged"))
        let identifier = try AppleIDAccountIdentifier(adsid: "apple-adsid")
        XCTAssertThrowsError(
            try AppleDeveloperPortalCredentials(
                accountIdentifier: identifier,
                developerToken: "token\nforged",
                expiresAt: Date().addingTimeInterval(60)))
    }
}
