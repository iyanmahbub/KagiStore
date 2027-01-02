//
//  ProfileValidatorTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// What a profile authorizes, and every reason it does not.
final class ProfileValidatorTests: XCTestCase {
    private let now = SigningTestFixtures.now
    private let certificate = Data(repeating: 0x30, count: 64)

    private func codes(_ report: ProfileValidator.Report) -> [ProfileValidator.Finding.Code] {
        report.findings.map(\.code)
    }

    // MARK: - Kinds

    func testADeviceProfileWithGetTaskAllowIsDevelopment() {
        let profile = SigningTestFixtures.profile(deviceUDID: "DEVICE-A", getTaskAllow: true)
        XCTAssertEqual(ProfileValidator.kind(of: profile), .development)
        XCTAssertTrue(ProfileValidator.Kind.development.installsOnDevice)
    }

    func testADeviceProfileWithoutGetTaskAllowIsAdHoc() {
        let profile = SigningTestFixtures.profile(deviceUDID: "DEVICE-A", getTaskAllow: false)
        XCTAssertEqual(ProfileValidator.kind(of: profile), .adHoc)
    }

    func testAProfileForEveryDeviceIsEnterprise() {
        let profile = SigningTestFixtures.profile(provisionsAllDevices: true)
        XCTAssertEqual(ProfileValidator.kind(of: profile), .enterprise)
    }

    func testAProfileWithNoDevicesIsDistribution() {
        let profile = SigningTestFixtures.profile(getTaskAllow: nil)
        XCTAssertEqual(ProfileValidator.kind(of: profile), .appStore)
        XCTAssertFalse(ProfileValidator.Kind.appStore.installsOnDevice)
    }

    func testADeviceProfileWithUnreadableEntitlementsIsNotGuessed() {
        // No get-task-allow anywhere: development and ad hoc are indistinguishable, so the
        // profile is reported as unrecognized rather than claimed to be either.
        let profile = SigningTestFixtures.profile(
            deviceUDID: "DEVICE-A", getTaskAllow: nil)
        XCTAssertEqual(ProfileValidator.kind(of: profile), .unknown)
        XCTAssertFalse(ProfileValidator.Kind.unknown.installsOnDevice)
    }

    // MARK: - Refusals

    func testAnExpiredProfileCannotSign() {
        let profile = SigningTestFixtures.profile(expiresIn: -60)
        let report = ProfileValidator.validate(
            profile, bundleIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: "DEVICE-A", now: now)
        XCTAssertFalse(report.isUsable)
        XCTAssertTrue(codes(report).contains(.expired))
        XCTAssertTrue(report.summary.contains("expired"))
    }

    func testAMismatchedTeamCannotSign() {
        let profile = SigningTestFixtures.profile(team: "OTHERTEAM1")
        let report = ProfileValidator.validate(
            profile, bundleIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: "DEVICE-A", now: now)
        XCTAssertFalse(report.isUsable)
        XCTAssertTrue(codes(report).contains(.teamMismatch))
    }

    func testABundleTheProfileDoesNotCoverCannotSign() {
        let profile = SigningTestFixtures.profile(bundle: "com.example.other")
        let report = ProfileValidator.validate(
            profile, bundleIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: "DEVICE-A", now: now)
        XCTAssertFalse(report.isUsable)
        XCTAssertTrue(codes(report).contains(.bundleNotCovered))
    }

    func testADeviceMissingFromTheProfileCannotSign() {
        let profile = SigningTestFixtures.profile(deviceUDID: "DEVICE-A")
        let report = ProfileValidator.validate(
            profile, bundleIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: "DEVICE-B", now: now)
        XCTAssertFalse(report.isUsable)
        XCTAssertTrue(codes(report).contains(.deviceNotIncluded))
    }

    func testACertificateTheProfileDoesNotListCannotSign() {
        let profile = SigningTestFixtures.profile(
            deviceUDID: "DEVICE-A", certificates: [Data(repeating: 0x31, count: 64)])
        let report = ProfileValidator.validate(
            profile, bundleIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: "DEVICE-A", now: now)
        XCTAssertFalse(report.isUsable)
        XCTAssertTrue(codes(report).contains(.certificateNotAuthorized))
    }

    func testAnUnverifiedProfileSignatureCannotSign() {
        let profile = SigningTestFixtures.profile(
            deviceUDID: "DEVICE-A", signatureVerified: false)
        let report = ProfileValidator.validate(
            profile, bundleIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: "DEVICE-A", now: now)
        XCTAssertFalse(report.isUsable)
        XCTAssertTrue(codes(report).contains(.signatureUnverified))
    }

    func testADistributionProfileIsRefusedWhenTheGoalIsAnInstall() {
        let profile = SigningTestFixtures.profile(getTaskAllow: nil)

        let forExport = ProfileValidator.validate(
            profile, bundleIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: nil, requiredForInstall: false, now: now)
        XCTAssertTrue(forExport.isUsable)

        let forInstall = ProfileValidator.validate(
            profile, bundleIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: nil, requiredForInstall: true, now: now)
        XCTAssertFalse(forInstall.isUsable)
        XCTAssertTrue(codes(forInstall).contains(.distributionProfileCannotInstall))
    }

    // MARK: - Reporting

    func testEveryProblemIsReportedNotJustTheFirst() {
        let profile = SigningTestFixtures.profile(
            team: "OTHERTEAM1", bundle: "com.example.other", expiresIn: -60)
        let report = ProfileValidator.validate(
            profile, bundleIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: nil, now: now)
        let reported = Set(codes(report))
        XCTAssertTrue(reported.contains(.expired))
        XCTAssertTrue(reported.contains(.teamMismatch))
        XCTAssertTrue(reported.contains(.bundleNotCovered))
        XCTAssertGreaterThanOrEqual(report.blockingFindings.count, 3)
    }

    func testADeviceProfileWithoutASelectedDeviceIsAdvisoryOnly() {
        let profile = SigningTestFixtures.profile(deviceUDID: "DEVICE-A")
        let report = ProfileValidator.validate(
            profile, bundleIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: nil, now: now)
        XCTAssertTrue(report.isUsable)
        XCTAssertTrue(codes(report).contains(.deviceScopedProfileWithoutDevice))
        XCTAssertEqual(report.advisoryFindings.count, 1)
    }

    func testTheMainProfileNeverAuthorizesAnExtension() {
        // The nested bundle is authorized by its own profile, never by the main app's.
        let main = SigningTestFixtures.profile(deviceUDID: "DEVICE-A")
        let widget = "com.example.app.widget"
        let report = ProfileValidator.validate(
            main, bundleIdentifier: widget, teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: "DEVICE-A",
            requiredForInstall: true, now: now)
        XCTAssertFalse(report.isUsable)
        XCTAssertTrue(codes(report).contains(.bundleNotCovered))
    }

    func testAValidCombinationIsAccepted() {
        let profile = SigningTestFixtures.profile(deviceUDID: "DEVICE-A")
        let report = ProfileValidator.validate(
            profile, bundleIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
            certificateDER: certificate, deviceUDID: "DEVICE-A",
            requiredForInstall: true, now: now)
        XCTAssertTrue(report.isUsable)
        XCTAssertTrue(report.findings.isEmpty)
        XCTAssertEqual(report.kind, .development)
    }

    // MARK: - Entitlements

    func testAnEntitlementTheProfileDoesNotAuthorizeIsRefused() {
        // Entitlement authorization stays in EntitlementsPolicy, which the signing
        // preflight already calls; this asserts the rule it enforces is fail-closed.
        let profile = SigningTestFixtures.profile(deviceUDID: "DEVICE-A")
        XCTAssertThrowsError(
            try EntitlementsPolicy.resolve(
                profile: profile,
                bundleIdentifier: "com.example.app",
                requested: ["com.apple.developer.icloud-services": ["CloudDocuments"]]))
    }
}
