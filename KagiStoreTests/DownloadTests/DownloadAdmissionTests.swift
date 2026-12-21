//
//  DownloadAdmissionTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Download admission: one registered identity object, compared by
/// identity — never by certificate bytes — and then run through the
/// shared availability rule, with a typed refusal either way.
final class DownloadAdmissionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeIdentity(
        label: String = "Fixture",
        notAfter: Date? = nil,
        bytes: Data = Data("cert".utf8)
    ) -> PKCS12Identity {
        PKCS12Identity(
            label: label, commonName: label,
            teamIdentifier: nil, notAfter: notAfter,
            certificateDER: bytes, issuerDER: Data("i".utf8),
            serialNumber: Data([1]), certificateChain: [],
            identity: nil, privateKey: nil)
    }

    private func refusal(
        from result: Result<
            PKCS12Identity,
            DownloadAdmission.Refusal
        >
    ) -> DownloadAdmission.Refusal? {
        guard case .failure(let refusal) = result else { return nil }
        return refusal
    }

    func testRegisteredObjectIsAccepted() {
        let identity = makeIdentity(notAfter: now.addingTimeInterval(360))
        let admission = DownloadAdmission(registering: identity)
        let result = admission.admit(identity, at: now)
        guard case .success(let admitted) = result else {
            return XCTFail("expected success, got \(String(describing: result))")
        }
        XCTAssertTrue(admitted === identity, "the registered object itself")
    }

    func testSameCertificateBytesFromAnotherImportAreRefused() {
        // A re-import replaces the stored instance: equal bytes, a
        // different object. Admission must not borrow across them.
        let registered = makeIdentity(bytes: Data("same".utf8))
        let reimported = makeIdentity(bytes: Data("same".utf8))
        let admission = DownloadAdmission(registering: registered)
        guard case .identityNotRegistered = refusal(from: admission.admit(reimported, at: now)) else {
            return XCTFail("expected identityNotRegistered")
        }
    }

    func testMissingIdentityIsRefused() {
        let admission = DownloadAdmission(registering: makeIdentity())
        guard case .identityMissing = refusal(from: admission.admit(nil, at: now)) else {
            return XCTFail("expected identityMissing")
        }
    }

    func testRevokedRegisteredIdentityIsRefusedWithEvidence() {
        let identity = makeIdentity(notAfter: now.addingTimeInterval(360))
        let admission = DownloadAdmission(registering: identity)
        guard
            case .unusable(.revoked)? = refusal(
                from: admission.admit(
                    identity,
                    isRevoked: true,
                    at: now))
        else {
            return XCTFail("expected unusable(.revoked)")
        }
    }

    func testExpiredRegisteredIdentityIsRefusedWithEvidence() {
        let past = now.addingTimeInterval(-60)
        let identity = makeIdentity(notAfter: past)
        let admission = DownloadAdmission(registering: identity)
        guard
            case .unusable(.expired(let date))? = refusal(
                from: admission.admit(
                    identity,
                    at: now))
        else {
            return XCTFail("expected unusable(.expired)")
        }
        XCTAssertEqual(date, past, "the refusal carries the expiry date")
    }

    func testUnapprovedIdentityIsRefused() {
        let identity = makeIdentity(notAfter: now.addingTimeInterval(360))
        let admission = DownloadAdmission(registering: identity)
        guard
            case .unusable(.notConsented)? = refusal(
                from: admission.admit(
                    identity,
                    isConsented: false,
                    at: now))
        else {
            return XCTFail("expected unusable(.notConsented)")
        }
    }

    func testRefusalDetailNamesTheReason() {
        let identity = makeIdentity(notAfter: now.addingTimeInterval(360))
        let admission = DownloadAdmission(registering: identity)
        XCTAssertTrue(
            DownloadAdmission.Refusal.identityMissing.detail
                .contains("identity"))
        XCTAssertTrue(
            DownloadAdmission.Refusal.identityNotRegistered.detail
                .contains("changed"))
        XCTAssertTrue(
            DownloadAdmission.Refusal.unusable(.revoked).detail
                .lowercased().contains("revoked"))
        XCTAssertTrue(
            DownloadAdmission.Refusal.unusable(.notConsented).detail
                .lowercased().contains("approved"))
        let revoked = refusal(
            from: admission.admit(
                identity,
                isRevoked: true, at: now))
        XCTAssertNotNil(revoked?.detail.isEmpty == false)
    }
}
