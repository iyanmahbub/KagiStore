//
//  CertificateProviderTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Certificate usability, decided from stated facts.
///
/// No real certificate, key or credential appears here. Each fixture is a description of a
/// certificate's properties, which is exactly what the provider is given in production via
/// `Evidence(identity:)`.
final class CertificateProviderTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let der = Data(repeating: 0x30, count: 64)

    private func evidence(
        commonName: String? = "Apple Distribution: Example (TEAM123456)",
        teamIdentifier: String? = "TEAM123456",
        notBefore: Date? = nil,
        notAfter: Date? = nil,
        keyStatus: PKCS12Identity.SigningKeyStatus = .available(algorithm: "RSA-2048"),
        keyPairVerified: Bool = true,
        chainByteCount: Int = 512
    ) -> CertificateProvider.Evidence {
        CertificateProvider.Evidence(
            commonName: commonName,
            teamIdentifier: teamIdentifier,
            notBefore: notBefore ?? now.addingTimeInterval(-86_400),
            notAfter: notAfter ?? now.addingTimeInterval(86_400 * 300),
            keyStatus: keyStatus,
            keyPairVerified: keyPairVerified,
            certificateDER: der,
            certificateChainByteCount: chainByteCount)
    }

    // MARK: - Validity

    func testACurrentDistributionCertificateIsUsable() {
        let assessment = CertificateProvider.assess(evidence(), now: now)
        XCTAssertTrue(assessment.isUsable)
        XCTAssertEqual(assessment.purpose, .distribution)
        XCTAssertTrue(assessment.summary.contains("distribution"))
    }

    func testAnExpiredCertificateCannotSign() {
        let assessment = CertificateProvider.assess(
            evidence(notAfter: now.addingTimeInterval(-60)), now: now)
        XCTAssertFalse(assessment.isUsable)
        guard case .expired = assessment.blockingIssues.first else {
            return XCTFail("expected expiry, got \(String(describing: assessment.blockingIssues.first))")
        }
    }

    func testACertificateThatIsNotYetValidCannotSign() {
        let assessment = CertificateProvider.assess(
            evidence(notBefore: now.addingTimeInterval(600)), now: now)
        XCTAssertFalse(assessment.isUsable)
        guard case .notYetValid = assessment.blockingIssues.first else {
            return XCTFail("expected a not-yet-valid date")
        }
    }

    func testACertificateWithoutAValidityWindowCannotSign() {
        let bare = CertificateProvider.Evidence(
            commonName: "Apple Development: Example (TEAM123456)",
            teamIdentifier: "TEAM123456",
            notBefore: nil, notAfter: nil,
            keyStatus: .available(algorithm: "RSA-2048"),
            keyPairVerified: true, certificateDER: der, certificateChainByteCount: 512)
        XCTAssertFalse(CertificateProvider.assess(bare, now: now).isUsable)
    }

    // MARK: - Key

    func testAnUnverifiedKeyPairCannotSign() {
        let assessment = CertificateProvider.assess(evidence(keyPairVerified: false), now: now)
        XCTAssertFalse(assessment.isUsable)
        XCTAssertTrue(assessment.blockingIssues.contains(.privateKeyNotVerified))
    }

    func testAMissingPrivateKeyCannotSign() {
        let assessment = CertificateProvider.assess(evidence(keyStatus: .unavailable), now: now)
        XCTAssertFalse(assessment.isUsable)
        XCTAssertTrue(assessment.blockingIssues.contains(.privateKeyUnavailable))
    }

    func testAnUnsupportedKeyAlgorithmCannotSign() {
        let assessment = CertificateProvider.assess(evidence(keyStatus: .unsupported), now: now)
        XCTAssertFalse(assessment.isUsable)
    }

    func testACertificateWithoutAChainCannotSign() {
        XCTAssertFalse(
            CertificateProvider.assess(evidence(chainByteCount: 0), now: now).isUsable)
    }

    func testACertificateWithoutATeamCannotSign() {
        let assessment = CertificateProvider.assess(evidence(teamIdentifier: nil), now: now)
        XCTAssertFalse(assessment.isUsable)
        XCTAssertTrue(assessment.blockingIssues.contains(.missingTeamIdentifier))
    }

    // MARK: - Purpose

    func testPurposeIsReadFromTheCertificateName() {
        XCTAssertEqual(
            CertificateProvider.purpose(forCommonName: "Apple Development: A (T)"), .development)
        XCTAssertEqual(
            CertificateProvider.purpose(forCommonName: "iPhone Distribution: A (T)"), .distribution)
        XCTAssertEqual(
            CertificateProvider.purpose(forCommonName: "Pass Type ID: pass.example"), .notCodeSigning("passes"))
        XCTAssertEqual(CertificateProvider.purpose(forCommonName: "Custom Name"), .codeSigning)
        XCTAssertEqual(CertificateProvider.purpose(forCommonName: nil), .unrecognized)
    }

    func testACertificateForSomethingElseCannotSignAnApp() {
        let assessment = CertificateProvider.assess(
            evidence(commonName: "Apple Push Services: com.example.app"), now: now)
        XCTAssertFalse(assessment.isUsable)
        guard case .purposeNotCodeSigning = assessment.blockingIssues.first else {
            return XCTFail("expected a purpose refusal")
        }
    }

    func testAnUnrecognisedNameIsNotARefusal() {
        // A name is a convention, not a signed property; only a name that says it is for
        // something else is evidence against signing.
        let assessment = CertificateProvider.assess(
            evidence(commonName: "Example Signing Certificate"), now: now)
        XCTAssertTrue(assessment.isUsable)
        XCTAssertEqual(assessment.purpose, .codeSigning)
    }

    // MARK: - Profile authorization

    func testAProfileAuthorizesOnlyTheCertificatesItLists() {
        let profile = SigningTestFixtures.profile(
            team: "TEAM123456", bundle: "com.example.app", deviceUDID: nil,
            certificates: [der])
        XCTAssertTrue(
            CertificateProvider.authorizationIssues(evidence(), in: profile).isEmpty)

        let other = SigningTestFixtures.profile(
            team: "TEAM123456", bundle: "com.example.app", deviceUDID: nil,
            certificates: [Data(repeating: 0x31, count: 64)])
        let issues = CertificateProvider.authorizationIssues(evidence(), in: other)
        XCTAssertEqual(issues, [.notAuthorizedByProfile(profileUUID: other.uuid)])
    }

    // MARK: - Inventory

    func testInventoryOffersDistributionBeforeDevelopment() {
        let development = evidence(commonName: "Apple Development: Example (TEAM123456)")
        let distribution = evidence(commonName: "Apple Distribution: Example (TEAM123456)")
        let expired = evidence(notAfter: now.addingTimeInterval(-1))

        let inventory = CertificateProvider.inventory(
            [development, expired, distribution], now: now)

        XCTAssertEqual(inventory.usable.count, 2)
        XCTAssertEqual(inventory.usable.first?.purpose, .distribution)
        XCTAssertEqual(inventory.unusable.count, 1)
        XCTAssertEqual(inventory.summary, "2 certificates can sign.")
    }

    func testAnEmptyInventorySaysSo() {
        let inventory = CertificateProvider.inventory([], now: now)
        XCTAssertTrue(inventory.usable.isEmpty)
        XCTAssertEqual(inventory.summary, "No signing certificate is held.")
    }

    func testInventoryFindsACertificateByItsBytes() {
        let inventory = CertificateProvider.inventory([evidence()], now: now)
        XCTAssertEqual(inventory.assessment(forCertificateDER: der)?.isUsable, true)
        XCTAssertNil(inventory.assessment(forCertificateDER: Data([0x00])))
    }
}
