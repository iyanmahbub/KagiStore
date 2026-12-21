//
//  SigningIdentityAvailabilityTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// The single availability rule: usable = consent ∧ non-revoked ∧
/// unexpired. Every surface that advertises or signs consults this
/// helper, so its scenarios are the contract.
final class SigningIdentityAvailabilityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func snapshot(
        notAfter: Date?,
        isRevoked: Bool = false,
        isConsented: Bool = true
    ) -> SigningIdentityAvailability.Snapshot {
        .init(
            notAfter: notAfter, isRevoked: isRevoked,
            isConsented: isConsented)
    }

    func testUnexpiredIdentityIsUsable() {
        let future = now.addingTimeInterval(360)
        XCTAssertEqual(
            SigningIdentityAvailability.verdict(
                snapshot(notAfter: future), at: now), .usable)
        XCTAssertTrue(
            SigningIdentityAvailability.isUsable(
                snapshot(notAfter: future), at: now))
    }

    func testRevokedIdentityIsNeverUsableEvenWithoutExpiry() {
        let snap = snapshot(notAfter: nil, isRevoked: true)
        XCTAssertEqual(
            SigningIdentityAvailability.verdict(snap, at: now),
            .revoked)
        XCTAssertFalse(SigningIdentityAvailability.isUsable(snap, at: now))
        // Installation has no valid window: the expiry guard sees an
        // already-expired date instead of unbounded time.
        XCTAssertEqual(
            SigningIdentityAvailability.installationExpiry(
                snap, at: now), .distantPast)
    }

    func testExpiredIdentityIsNotUsable() {
        let past = now.addingTimeInterval(-60)
        let snap = snapshot(notAfter: past)
        XCTAssertEqual(
            SigningIdentityAvailability.verdict(snap, at: now),
            .expired(past))
        XCTAssertFalse(SigningIdentityAvailability.isUsable(snap, at: now))
        XCTAssertEqual(
            SigningIdentityAvailability.installationExpiry(
                snap, at: now), .distantPast)
    }

    func testUnboundedExpiryIsUsableButRevocationStillWins() {
        XCTAssertTrue(
            SigningIdentityAvailability.isUsable(
                snapshot(notAfter: nil), at: now))
        XCTAssertFalse(
            SigningIdentityAvailability.isUsable(
                snapshot(notAfter: nil, isRevoked: true), at: now))
    }

    func testMissingConsentRefusesBeforeExpiryIsEvenConsidered() {
        let snap = snapshot(
            notAfter: now.addingTimeInterval(360),
            isConsented: false)
        XCTAssertEqual(
            SigningIdentityAvailability.verdict(snap, at: now),
            .notConsented)
        XCTAssertFalse(SigningIdentityAvailability.isUsable(snap, at: now))
    }

    func testOnlyRevokedOrExpiredIdentitiesDoNotAdvertiseAnUpdate() {
        let usable = snapshot(notAfter: now.addingTimeInterval(360))
        let expired = snapshot(notAfter: now.addingTimeInterval(-60))
        let revoked = snapshot(notAfter: nil, isRevoked: true)

        XCTAssertTrue(
            SigningIdentityAvailability.hasUsableIdentity(
                in: [usable, expired, revoked], at: now))
        XCTAssertFalse(
            SigningIdentityAvailability.hasUsableIdentity(
                in: [expired, revoked], at: now),
            "a set without one usable identity must not advertise")
        XCTAssertFalse(
            SigningIdentityAvailability.hasUsableIdentity(
                in: [], at: now),
            "an empty set never reports success")
    }

    func testInstallationExpiryPassesThroughTheUnexpiredDate() {
        let future = now.addingTimeInterval(360)
        XCTAssertEqual(
            SigningIdentityAvailability.installationExpiry(
                snapshot(notAfter: future), at: now), future)
        XCTAssertNil(
            SigningIdentityAvailability.installationExpiry(
                snapshot(notAfter: nil), at: now),
            "unbounded stays unbounded while usable")
    }

    func testSnapshotReadsTheStoredIdentityExpiry() {
        let past = Date(timeIntervalSince1970: 1)
        let identity = PKCS12Identity(
            label: "L", commonName: nil, teamIdentifier: nil,
            notAfter: past, certificateDER: Data("c".utf8),
            issuerDER: Data("i".utf8), serialNumber: Data([1]),
            certificateChain: [], identity: nil, privateKey: nil)
        let snap = SigningIdentityAvailability.snapshot(
            for: identity, isRevoked: false)
        XCTAssertEqual(snap.notAfter, past)
        XCTAssertEqual(
            SigningIdentityAvailability.verdict(snap, at: now),
            .expired(past))
    }
}
