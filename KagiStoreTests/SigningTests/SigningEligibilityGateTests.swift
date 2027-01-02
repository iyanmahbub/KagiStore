//
//  SigningEligibilityGateTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// The gates the signing preflight now calls before any byte is signed.
final class SigningEligibilityGateTests: XCTestCase {
    private let now = SigningTestFixtures.now
    private let der = Data(repeating: 0x30, count: 64)

    private func evidence(
        notAfter: Date? = nil, keyPairVerified: Bool = true,
        commonName: String = "Apple Distribution: Example (TEAM123456)"
    ) -> CertificateProvider.Evidence {
        CertificateProvider.Evidence(
            commonName: commonName,
            teamIdentifier: "TEAM123456",
            notBefore: now.addingTimeInterval(-86_400),
            notAfter: notAfter ?? now.addingTimeInterval(86_400 * 200),
            keyStatus: .available(algorithm: "RSA-2048"),
            keyPairVerified: keyPairVerified,
            certificateDER: der,
            certificateChainByteCount: 512)
    }

    func testTheCertificateGateRefusesAnExpiredCertificate() {
        XCTAssertThrowsError(
            try SigningEligibility.certificateGate(
                evidence: evidence(notAfter: now.addingTimeInterval(-1)), now: now))
    }

    func testTheCertificateGateRefusesAnUnverifiedKeyPair() {
        XCTAssertThrowsError(
            try SigningEligibility.certificateGate(
                evidence: evidence(keyPairVerified: false), now: now))
    }

    func testTheCertificateGateAcceptsAUsableCertificate() throws {
        try SigningEligibility.certificateGate(evidence: evidence(), now: now)
    }

    func testTheProfileGateRefusesADistributionProfileForAnInstall() {
        let profile = SigningTestFixtures.profile(getTaskAllow: nil)
        XCTAssertThrowsError(
            try SigningEligibility.profileGate(
                profile: profile, bundleIdentifier: "com.example.app",
                teamIdentifier: "TEAM123456", certificateDER: der,
                deviceUDID: nil, requiredForInstall: true, now: now))
    }

    func testTheProfileGateAllowsADistributionProfileForExport() {
        // Export and OTA handoff are not installs, so a distribution profile stays valid
        // there; the gate is not a blanket refusal of the kind.
        let profile = SigningTestFixtures.profile(getTaskAllow: nil)
        XCTAssertNoThrow(
            try SigningEligibility.profileGate(
                profile: profile, bundleIdentifier: "com.example.app",
                teamIdentifier: "TEAM123456", certificateDER: der,
                deviceUDID: nil, requiredForInstall: false, now: now))
    }

    func testTheProfileGateRefusesACertificateTheProfileDoesNotList() {
        let profile = SigningTestFixtures.profile(deviceUDID: "DEVICE-A")
        let otherCertificate = Data(repeating: 0x31, count: 64)
        XCTAssertThrowsError(
            try SigningEligibility.profileGate(
                profile: profile, bundleIdentifier: "com.example.app",
                teamIdentifier: "TEAM123456", certificateDER: otherCertificate,
                deviceUDID: "DEVICE-A", now: now))
    }

    func testTheProfileGateAcceptsAValidCombination() throws {
        let profile = SigningTestFixtures.profile(deviceUDID: "DEVICE-A")
        try SigningEligibility.profileGate(
            profile: profile, bundleIdentifier: "com.example.app",
            teamIdentifier: "TEAM123456", certificateDER: der,
            deviceUDID: "DEVICE-A", requiredForInstall: true, now: now)
    }
}
