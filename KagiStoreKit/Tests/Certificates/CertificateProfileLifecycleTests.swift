//
//  CertificateProfileLifecycleTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreKit

final class CertificateProfileLifecycleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let certificateDER = Data("public-certificate-der".utf8)
    private let mainBundle = "com.example.app"
    private let extensionBundle = "com.example.app.widget"

    func testExpiryForecastUsesAbsoluteBoundariesIndependentOfCalendarTimeZone() {
        let secondsPerDay: TimeInterval = 86_400
        XCTAssertEqual(
            CertificateProfileLifecycle.expiryForecast(
                expiration: now, now: now), .expired)
        XCTAssertEqual(
            CertificateProfileLifecycle.expiryForecast(
                expiration: now.addingTimeInterval(secondsPerDay * 7), now: now),
            .within7Days)
        XCTAssertEqual(
            CertificateProfileLifecycle.expiryForecast(
                expiration: now.addingTimeInterval(secondsPerDay * 30), now: now),
            .within30Days)
        XCTAssertEqual(
            CertificateProfileLifecycle.expiryForecast(
                expiration: now.addingTimeInterval(secondsPerDay * 90), now: now),
            .within90Days)
        XCTAssertEqual(
            CertificateProfileLifecycle.expiryForecast(
                expiration: now.addingTimeInterval(secondsPerDay * 90 + 1), now: now),
            .beyond90Days)
        XCTAssertEqual(
            CertificateProfileLifecycle.remainingWholeDays(
                until: now.addingTimeInterval(secondsPerDay * 7 - 1), now: now),
            6)
        XCTAssertEqual(
            CertificateProfileLifecycle.remainingWholeDays(until: now, now: now), 0)

        let iso = ISO8601DateFormatter()
        let sameInstantUTC = try! XCTUnwrap(iso.date(from: "2027-01-15T08:00:00Z"))
        let sameInstantOffset = try! XCTUnwrap(iso.date(from: "2027-01-15T00:00:00-08:00"))
        XCTAssertEqual(sameInstantUTC, sameInstantOffset)
        XCTAssertEqual(
            CertificateProfileLifecycle.expiryForecast(
                expiration: sameInstantUTC.addingTimeInterval(secondsPerDay * 7),
                now: sameInstantOffset),
            .within7Days)
    }

    func testCurrentCertificateRequiresFreshVerifiedGoodOCSPBeforeUsableState() {
        let current = identity(
            notBefore: now.addingTimeInterval(-60),
            notAfter: now.addingTimeInterval(365 * 86_400))
        XCTAssertEqual(
            CertificateProfileLifecycle.certificateStatus(current, now: now),
            .revocationUnknown)
        XCTAssertEqual(
            CertificateProfileLifecycle.certificateStatus(
                current, revocation: goodRevocation(), certificateDER: certificateDER, now: now),
            .usable)
    }

    func testCertificateExpiredNotYetValidMissingKeyAndUnsupportedStates() {
        XCTAssertEqual(
            CertificateProfileLifecycle.certificateStatus(
                identity(notBefore: now.addingTimeInterval(-60), notAfter: now), now: now),
            .expired)
        XCTAssertEqual(
            CertificateProfileLifecycle.certificateStatus(
                identity(notBefore: now.addingTimeInterval(1), notAfter: now.addingTimeInterval(60)),
                now: now),
            .notYetValid)
        XCTAssertEqual(
            CertificateProfileLifecycle.certificateStatus(
                identity(notBefore: now.addingTimeInterval(-60), notAfter: now.addingTimeInterval(60),
                    keyStatus: .unavailable), now: now),
            .missingPrivateKey)
        XCTAssertEqual(
            CertificateProfileLifecycle.certificateStatus(
                identity(notBefore: now.addingTimeInterval(-60), notAfter: now.addingTimeInterval(60),
                    keyStatus: .unsupported), now: now),
            .unsupportedKey)
        XCTAssertEqual(
            CertificateProfileLifecycle.certificateStatus(
                identity(notBefore: nil, notAfter: now.addingTimeInterval(60)), now: now),
            .invalid)
    }

    func testRevokedStatusRequiresFreshAuthenticatedCertificateBoundEvidence() {
        let producedAt = now.addingTimeInterval(-60)
        let goodEvidence = RevocationStatus(
            state: .revoked,
            revokedAt: now.addingTimeInterval(-120),
            checkedAt: now,
            producedAt: producedAt,
            certificateFingerprint: Data(SHA256.hash(data: certificateDER)),
            signatureVerified: true)
        let unverifiedEvidence = RevocationStatus(
            state: .revoked,
            checkedAt: now,
            producedAt: producedAt,
            certificateFingerprint: Data(SHA256.hash(data: certificateDER)),
            signatureVerified: false)
        let validIdentity = identity(
            notBefore: now.addingTimeInterval(-60),
            notAfter: now.addingTimeInterval(365 * 86_400))

        XCTAssertEqual(
            CertificateProfileLifecycle.certificateStatus(
                validIdentity, revocation: goodEvidence, certificateDER: certificateDER, now: now),
            .revoked)
        XCTAssertEqual(
            CertificateProfileLifecycle.certificateStatus(
                validIdentity, revocation: unverifiedEvidence,
                certificateDER: certificateDER, now: now), .revocationUnknown)
    }

    func testVerifiedUnverifiedExpiredAndNotYetValidProfileStates() {
        XCTAssertEqual(
            CertificateProfileLifecycle.profileStatus(profile(expiration: now.addingTimeInterval(90 * 86_400)), now: now),
            .expiringWithin90Days)
        XCTAssertEqual(
            CertificateProfileLifecycle.profileStatus(
                profile(expiration: now.addingTimeInterval(60), verified: false), now: now),
            .unverified)
        XCTAssertEqual(
            CertificateProfileLifecycle.profileStatus(profile(expiration: now), now: now),
            .expired)
        XCTAssertEqual(
            CertificateProfileLifecycle.profileStatus(
                profile(expiration: now.addingTimeInterval(60), created: now.addingTimeInterval(1)),
                now: now),
            .notYetValid)
        XCTAssertEqual(
            CertificateProfileLifecycle.profileStatus(
                profile(expiration: now.addingTimeInterval(60), platforms: ["macOS"]), now: now),
            .unsupported)
        XCTAssertEqual(
            CertificateProfileLifecycle.profileStatus(
                profile(
                    expiration: now.addingTimeInterval(60),
                    created: now.addingTimeInterval(120)), now: now),
            .invalid)
    }

    func testVerifiedCertificateFingerprintAndTeamMustMatchForRelationship() {
        let profile = profile(
            expiration: now.addingTimeInterval(30 * 86_400), certificates: [certificateDER])
        let evidence = identity(
            notBefore: now.addingTimeInterval(-60), notAfter: now.addingTimeInterval(365 * 86_400))
        XCTAssertEqual(
            CertificateProfileLifecycle.relationship(
                identity: evidence, profile: profile, bundleIdentifier: mainBundle,
                revocation: goodRevocation(), certificateDER: certificateDER, now: now),
            .authorized)

        let otherFingerprint = identity(
            fingerprint: String(repeating: "a", count: 64),
            notBefore: now.addingTimeInterval(-60), notAfter: now.addingTimeInterval(365 * 86_400))
        XCTAssertEqual(
            CertificateProfileLifecycle.relationship(
                identity: otherFingerprint, profile: profile, now: now),
            .certificateNotAuthorized)

        let wrongTeam = identity(
            team: "OTHERTEAM99",
            notBefore: now.addingTimeInterval(-60), notAfter: now.addingTimeInterval(365 * 86_400))
        XCTAssertEqual(
            CertificateProfileLifecycle.relationship(
                identity: wrongTeam, profile: profile, now: now),
            .teamMismatch)

        let keyUnavailable = identity(
            notBefore: now.addingTimeInterval(-60),
            notAfter: now.addingTimeInterval(365 * 86_400),
            keyStatus: .unavailable)
        XCTAssertEqual(
            CertificateProfileLifecycle.relationship(
                identity: keyUnavailable, profile: profile,
                revocation: goodRevocation(), certificateDER: certificateDER, now: now),
            .certificateUnavailable)
    }

    func testUnverifiedProfileNeverAuthorizesEvenWithMatchingCertificateBytes() {
        let unverified = profile(
            expiration: now.addingTimeInterval(30 * 86_400), verified: false,
            certificates: [certificateDER])
        XCTAssertEqual(
            CertificateProfileLifecycle.relationship(
                identity: identity(
                    notBefore: now.addingTimeInterval(-60),
                    notAfter: now.addingTimeInterval(365 * 86_400)),
                profile: unverified, now: now),
            .unverifiedProfile)
    }

    func testNestedBundleRelationshipDoesNotSubstituteMainProfile() throws {
        let main = profile(
            expiration: now.addingTimeInterval(30 * 86_400),
            bundle: mainBundle, uuid: "11111111-1111-4111-8111-111111111111",
            certificates: [certificateDER])
        let nested = profile(
            expiration: now.addingTimeInterval(30 * 86_400),
            bundle: extensionBundle, uuid: "22222222-2222-4222-8222-222222222222",
            certificates: [certificateDER])
        let evidence = identity(
            notBefore: now.addingTimeInterval(-60), notAfter: now.addingTimeInterval(365 * 86_400))

        XCTAssertEqual(
            CertificateProfileLifecycle.relationship(
                identity: evidence, profile: main, bundleIdentifier: extensionBundle, now: now),
            .bundleMismatch)
        XCTAssertEqual(
            CertificateProfileLifecycle.relationship(
                identity: evidence, profile: nested, bundleIdentifier: extensionBundle,
                revocation: goodRevocation(), certificateDER: certificateDER, now: now),
            .authorized)
        XCTAssertEqual(
            try SigningEligibility.assignedProfile(
                for: extensionBundle, among: [main, nested], selectedUUID: nested.uuid).uuid,
            nested.uuid)
        XCTAssertThrowsError(
            try SigningEligibility.assignedProfile(
                for: extensionBundle, among: [main, nested], selectedUUID: main.uuid))
    }

    func testExpiredRelationshipIsRecomputedAndSavedImpactUsesExactFingerprint() {
        let expiringProfile = profile(
            expiration: now.addingTimeInterval(60), certificates: [certificateDER])
        let evidence = identity(
            notBefore: now.addingTimeInterval(-60), notAfter: now.addingTimeInterval(365 * 86_400))
        XCTAssertEqual(
            CertificateProfileLifecycle.relationship(
                identity: evidence, profile: expiringProfile,
                revocation: goodRevocation(), certificateDER: certificateDER, now: now), .authorized)
        XCTAssertEqual(
            CertificateProfileLifecycle.relationship(
                identity: evidence, profile: expiringProfile,
                now: now.addingTimeInterval(61)), .profileExpired)

        let fingerprint = evidence.fingerprint
        let references = [
            "com.example.app": fingerprint,
            "com.example.widget": fingerprint.uppercased(),
            "com.example.other": String(repeating: "b", count: 64),
        ]
        XCTAssertEqual(
            CertificateProfileLifecycle.configuredBundles(
                referencing: fingerprint, referencesByBundleIdentifier: references),
            ["com.example.app", "com.example.widget"])
    }

    func testLifecycleEvidenceContainsOnlySafeDerivedIdentityFields() {
        let evidence = identity(
            notBefore: now.addingTimeInterval(-60), notAfter: now.addingTimeInterval(60))
        let fields = Set(Mirror(reflecting: evidence).children.compactMap(\.label))
        XCTAssertEqual(
            fields,
            Set(["fingerprint", "teamIdentifier", "notBefore", "notAfter", "keyStatus", "certificateKeyMatchVerified"]))
        XCTAssertFalse(fields.contains("certificateDER"))
        XCTAssertFalse(fields.contains("privateKey"))
        XCTAssertFalse(fields.contains("password"))
        XCTAssertFalse(fields.contains("pkcs12"))
    }

    private func goodRevocation() -> RevocationStatus {
        RevocationStatus(
            state: .valid,
            checkedAt: now,
            producedAt: now.addingTimeInterval(-60),
            certificateFingerprint: Data(SHA256.hash(data: certificateDER)),
            signatureVerified: true)
    }

    private func identity(
        fingerprint: String? = nil,
        team: String? = "TEAM123456",
        notBefore: Date?,
        notAfter: Date?,
        keyStatus: PKCS12Identity.SigningKeyStatus = .available(algorithm: "ECDSA"),
        keyMatchVerified: Bool = true
    ) -> CertificateProfileLifecycle.IdentityEvidence {
        CertificateProfileLifecycle.IdentityEvidence(
            fingerprint: fingerprint ?? CertificateProfileLifecycle.fingerprint(certificateDER),
            teamIdentifier: team,
            notBefore: notBefore,
            notAfter: notAfter,
            keyStatus: keyStatus,
            certificateKeyMatchVerified: keyMatchVerified)
    }

    private func profile(
        expiration: Date,
        created: Date? = nil,
        verified: Bool = true,
        bundle: String? = nil,
        uuid: String = "33333333-3333-4333-8333-333333333333",
        team: String = "TEAM123456",
        certificates: [Data] = [],
        platforms: [String] = ["iOS"]
    ) -> ProvisioningProfile {
        let appID = bundle ?? mainBundle
        let entitlements: [String: Any] = [
            "application-identifier": "PREFIX1234.\(appID)",
            "team-identifier": team,
            "com.apple.developer.team-identifier": team,
            "get-task-allow": true,
            "platforms": platforms,
        ]
        let entitlementsData = try! PropertyListSerialization.data(
            fromPropertyList: entitlements, format: .binary, options: 0)
        return ProvisioningProfile(
            name: "Lifecycle fixture",
            uuid: uuid,
            teamName: "Example Team",
            teamIdentifiers: [team],
            applicationIdentifierPrefixes: ["PREFIX1234"],
            appName: "Fixture",
            creationDate: created,
            expirationDate: expiration,
            entitlementsData: entitlementsData,
            developerCertificates: certificates,
            provisionedDevices: ["DEVICE-1"],
            provisionsAllDevices: false,
            rawData: Data("test fixture".utf8),
            signatureVerified: verified)
    }
}
