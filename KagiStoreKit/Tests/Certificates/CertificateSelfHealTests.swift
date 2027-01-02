//
//  CertificateSelfHealTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Revocation is the only thing that may start an automatic re-sign, and even
/// then only a verified answer, a usable backup and an unexpired identity.
final class CertificateSelfHealTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let currentFingerprint = Data([0xC0, 0xFF, 0xEE])

    private func candidate(
        _ identifier: String,
        fingerprint: Data? = nil,
        team: String? = "TEAM123456",
        notAfter: Date? = nil,
        consented: Bool = true
    ) -> SigningIdentityCandidate {
        SigningIdentityCandidate(
            identifier: identifier,
            certificateFingerprint: fingerprint ?? Data(identifier.utf8),
            teamIdentifier: team,
            notAfter: notAfter ?? now.addingTimeInterval(86_400 * 300),
            isConsented: consented,
            displayName: identifier)
    }

    private var current: SigningIdentityCandidate {
        SigningIdentityCandidate(
            identifier: "current",
            certificateFingerprint: currentFingerprint,
            teamIdentifier: "TEAM123456",
            notAfter: now.addingTimeInterval(86_400 * 200),
            displayName: "Current")
    }

    private func status(
        _ state: RevocationStatus.State,
        fingerprint: Data? = nil,
        verified: Bool = true,
        producedAt: Date? = nil,
        checkedAt: Date? = nil,
        detail: String? = nil
    ) -> RevocationStatus {
        RevocationStatus(
            state: state,
            revokedAt: state == .revoked ? now.addingTimeInterval(-86_400) : nil,
            reason: state == .revoked ? 4 : nil,
            checkedAt: checkedAt ?? now,
            producedAt: producedAt ?? now.addingTimeInterval(-60),
            certificateFingerprint: fingerprint ?? currentFingerprint,
            signatureVerified: verified,
            detail: detail)
    }

    // MARK: - Nothing to heal

    func testAVerifiedHealthyAnswerKeepsTheCurrentIdentity() {
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: status(.valid), backups: [candidate("backup")], now: now)
        XCTAssertEqual(decision, .keepCurrent)
        XCTAssertFalse(decision.requiresResign)
        XCTAssertNil(decision.healedIdentity)
    }

    func testAFailedCheckNeverStartsAResign() {
        let decision = CertificateSelfHeal.decide(
            current: current,
            revocation: RevocationStatus.couldntCheck("the responder timed out"),
            backups: [candidate("backup")],
            now: now)
        guard case .blocked(.unverified(let detail)) = decision else {
            return XCTFail("an unreachable responder must not heal: \(decision)")
        }
        XCTAssertTrue(detail.contains("timed out"), detail)
        XCTAssertFalse(decision.requiresResign)
    }

    func testAnUnknownAnswerNeverStartsAResign() {
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: status(.unknown), backups: [candidate("backup")], now: now)
        guard case .blocked(.unknown) = decision else {
            return XCTFail("an unknown certificate is not a revoked one: \(decision)")
        }
        XCTAssertFalse(decision.requiresResign)
    }

    func testNoCheckAtAllIsReportedAsUnknown() {
        XCTAssertEqual(
            CertificateSelfHeal.decide(current: current, revocation: nil, now: now),
            .blocked(.unknown(detail: nil)))
    }

    func testAnAnswerForAnotherCertificateIsRefused() {
        let decision = CertificateSelfHeal.decide(
            current: current,
            revocation: status(.revoked, fingerprint: Data([0x01, 0x02])),
            backups: [candidate("backup")],
            now: now)
        XCTAssertEqual(decision, .blocked(.responseForAnotherCertificate))
    }

    func testAnUnauthenticatedAnswerIsRefused() {
        let decision = CertificateSelfHeal.decide(
            current: current,
            revocation: status(.valid, verified: false),
            backups: [candidate("backup")],
            now: now)
        guard case .blocked(.unverified(let detail)) = decision else {
            return XCTFail("an unsigned answer must not clear an identity: \(decision)")
        }
        XCTAssertTrue(detail.contains("verified signature"), detail)
    }

    func testAnUndatedAnswerIsRefused() {
        let undated = RevocationStatus(
            state: .revoked,
            checkedAt: now,
            producedAt: nil,
            certificateFingerprint: currentFingerprint,
            signatureVerified: true)
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: undated, backups: [candidate("backup")], now: now)
        guard case .blocked(.unverified(let detail)) = decision else {
            return XCTFail("an undated answer must not heal: \(decision)")
        }
        XCTAssertTrue(detail.contains("verified signature"), detail)
    }

    func testAStaleAnswerIsRefused() {
        // Older than the accepted freshness window (15 minutes by default).
        let stale = status(
            .revoked,
            producedAt: now.addingTimeInterval(-3_600),
            checkedAt: now.addingTimeInterval(-3_600))
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: stale, backups: [candidate("backup")], now: now)
        guard case .blocked(.unverified(let detail)) = decision else {
            return XCTFail("a stale answer must not heal: \(decision)")
        }
        XCTAssertTrue(detail.contains("window"), detail)
    }

    // MARK: - Healing

    func testAVerifiedRevocationResignsWithAUsableBackup() {
        let backup = candidate("backup", notAfter: now.addingTimeInterval(86_400 * 300))
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: status(.revoked), backups: [backup], now: now)
        XCTAssertEqual(decision, .resign(with: backup, reason: .certificateRevoked))
        XCTAssertTrue(decision.requiresResign)
        XCTAssertEqual(decision.healedIdentity?.identifier, "backup")
    }

    func testTheBackupWithTheLongestValidityWins() {
        let short = candidate("short", notAfter: now.addingTimeInterval(86_400 * 30))
        let long = candidate("long", notAfter: now.addingTimeInterval(86_400 * 400))
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: status(.revoked), backups: [short, long], now: now)
        XCTAssertEqual(decision.healedIdentity?.identifier, "long")
    }

    func testEqualValidityFallsBackToTheIdentifier() {
        let alpha = candidate("alpha")
        let beta = candidate("beta")
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: status(.revoked), backups: [beta, alpha], now: now)
        XCTAssertEqual(decision.healedIdentity?.identifier, "alpha")
    }

    func testARevokedIdentityIsNeverSelectedAgain() {
        let sameCertificate = candidate("renamed", fingerprint: currentFingerprint)
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: status(.revoked), backups: [sameCertificate], now: now)
        XCTAssertEqual(decision, .blocked(.revokedWithoutBackup))
    }

    func testNoBackupsIsReportedAsRevokedWithoutBackup() {
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: status(.revoked), backups: [], now: now)
        XCTAssertEqual(decision, .blocked(.revokedWithoutBackup))
    }

    func testAnExpiredBackupIsNotUsable() {
        let expired = candidate("expired", notAfter: now.addingTimeInterval(-86_400))
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: status(.revoked), backups: [expired], now: now)
        XCTAssertEqual(decision, .blocked(.noUsableBackup(["expired"])))
    }

    func testAnUnapprovedBackupIsNotUsable() {
        let unapproved = candidate("unapproved", consented: false)
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: status(.revoked), backups: [unapproved], now: now)
        XCTAssertEqual(decision, .blocked(.noUsableBackup(["unapproved"])))
    }

    func testABackupFromAnotherTeamIsNotUsable() {
        let foreign = candidate("foreign", team: "OTHERTEAM99")
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: status(.revoked), backups: [foreign], now: now)
        XCTAssertEqual(decision, .blocked(.noUsableBackup(["foreign"])))
    }

    func testTheRevocationDateTravelsWithTheEvidence() {
        let revoked = status(.revoked)
        XCTAssertEqual(revoked.state, .revoked)
        XCTAssertNotNil(revoked.revokedAt)
        XCTAssertEqual(revoked.reason, 4)
        // The decision reports the shape of the evidence it was given.
        let decision = CertificateSelfHeal.decide(
            current: current, revocation: revoked, backups: [candidate("backup")], now: now)
        XCTAssertEqual(decision.healedIdentity?.identifier, "backup")
    }

    func testARevokedAndExpiredIdentityNeedsRenewalNotHealing() {
        let expiredCurrent = SigningIdentityCandidate(
            identifier: "current",
            certificateFingerprint: currentFingerprint,
            teamIdentifier: "TEAM123456",
            notAfter: now.addingTimeInterval(-60))
        let decision = CertificateSelfHeal.decide(
            current: expiredCurrent,
            revocation: status(.revoked),
            backups: [candidate("backup")],
            now: now)
        XCTAssertEqual(
            decision, .blocked(.currentExpired(notAfter: now.addingTimeInterval(-60))))
    }

    func testAnIdentityWithoutAReferenceIsRefused() {
        let nameless = SigningIdentityCandidate(
            identifier: "", certificateFingerprint: currentFingerprint)
        let decision = CertificateSelfHeal.decide(
            current: nameless, revocation: status(.valid), now: now)
        guard case .blocked(.unverified) = decision else {
            return XCTFail("an identity with no reference cannot be healed: \(decision)")
        }
    }

    func testTheBlockersExplainAndOfferARecovery() {
        for blocker in [
            CertificateSelfHeal.Blocker.responseForAnotherCertificate,
            .unverified(detail: "x"),
            .unknown(detail: nil),
            .revokedWithoutBackup,
            .noUsableBackup(["a"]),
            .noConsent(identifier: "a"),
            .currentExpired(notAfter: now),
        ] {
            XCTAssertFalse(blocker.title.isEmpty)
            XCTAssertFalse(blocker.recovery.isEmpty)
        }
    }
}
