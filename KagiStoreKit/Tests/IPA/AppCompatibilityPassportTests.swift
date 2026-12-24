//
//  AppCompatibilityPassportTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class AppCompatibilityPassportTests: XCTestCase {
    func testPassportIncludesDeclaredPackageCapabilitiesAndPublisherAttribution() throws {
        let base = try makeReport(bundleID: "com.example.declarations")
        let withDeclarations = try replacing(base, changes: [
            "registeredURLSchemes": ["example"],
            "backgroundModes": ["audio"],
            "fileSharingEnabled": true,
            "privacyUsageDescriptions": [["key": "NSCameraUsageDescription", "reason": "fixture"]],
        ])
        let passport = try AppCompatibilityPassportService(directoryURL: temporaryDirectory())
            .refresh(from: withDeclarations, publisher: "Fixture Publisher", persist: false)
        XCTAssertEqual(passport.packageIdentity, "com.example.declarations")
        XCTAssertEqual(passport.version, "1.0")
        XCTAssertEqual(passport.publisher, "Fixture Publisher")
        XCTAssertEqual(passport.declaredURLs, ["example"])
        XCTAssertEqual(passport.backgroundModes, ["audio"])
        XCTAssertTrue(passport.fileSharingEnabled == true)
        XCTAssertEqual(passport.privacyDeclarations, ["NSCameraUsageDescription"])
    }

    func testKnownDeviceOSFamilyAndArchitectureAreComparedToPackageEvidence() throws {
        let report = try makeReport(
            bundleID: "com.example.phone", minimumOS: "17.2", families: [1])
        let service = AppCompatibilityPassportService(directoryURL: temporaryDirectory())
        let known = try service.refresh(
            from: report,
            device: .init(productType: "iPhone16,1", osVersion: "17.4", architectures: ["arm64"]),
            persist: false)
        XCTAssertEqual(finding("device.minimum-os", in: known)?.status, .verifiedCompatible)
        XCTAssertEqual(finding("device.family", in: known)?.status, .verifiedCompatible)
        XCTAssertEqual(finding("device.architecture", in: known)?.status, .verifiedCompatible)

        let incompatible = try service.refresh(
            from: report,
            device: .init(productType: "iPad14,1", osVersion: "16.7", architectures: ["x86_64"]),
            persist: false)
        XCTAssertEqual(finding("device.minimum-os", in: incompatible)?.status, .blocked)
        XCTAssertEqual(finding("device.family", in: incompatible)?.status, .blocked)
        XCTAssertEqual(finding("device.architecture", in: incompatible)?.status, .blocked)
    }

    func testExtensionMinimumOSAndArchitectureAreAssessedSeparately() throws {
        let base = try makeReport(bundleID: "com.example.host", minimumOS: "16.0")
        let reportWithExtension = try replacing(base, changes: [
            "extensionInventory": [[
                "bundleIdentifier": "com.example.host.widget",
                "name": "Widget", "versionString": "1.0",
                "minimumOSVersion": "18.0", "architectures": ["x86_64"],
            ]],
        ])
        let passport = try AppCompatibilityPassportService(directoryURL: temporaryDirectory()).refresh(
            from: reportWithExtension,
            device: .init(osVersion: "17.0", architectures: ["arm64"]),
            persist: false)
        XCTAssertEqual(
            finding("extension.minimum-os.com.example.host.widget", in: passport)?.status,
            .blocked)
        XCTAssertEqual(
            finding("extension.architecture.com.example.host.widget", in: passport)?.status,
            .blocked)
    }

    func testUnknownDeviceFactsRemainUnknownRatherThanAssumedCompatible() throws {
        let report = try makeReport(
            bundleID: "com.example.unknown", minimumOS: "18.0", families: [1, 2])
        let passport = try AppCompatibilityPassportService(directoryURL: temporaryDirectory())
            .refresh(from: report, persist: false)
        XCTAssertEqual(finding("device.minimum-os", in: passport)?.status, .unknown)
        XCTAssertEqual(finding("device.family", in: passport)?.status, .unknown)
        XCTAssertEqual(finding("device.architecture", in: passport)?.status, .unknown)
    }

    func testMissingIdentityAndUnverifiedSigningEvidenceNeverPassReadiness() throws {
        let report = try makeReport(bundleID: "com.example.signing")
        let service = AppCompatibilityPassportService(directoryURL: temporaryDirectory())
        let missing = try service.refresh(from: report, persist: false)
        XCTAssertEqual(finding("signing.readiness", in: missing)?.status, .notChecked)

        let profileOnly = AppCompatibilityPassport.SigningEvidence(
            identityReference: "public-cert-sha256", profileUUID: "profile-uuid",
            profileCMSVerified: false, codeCMSVerified: false)
        let unverified = try service.refresh(from: report, signing: profileOnly, persist: false)
        XCTAssertEqual(finding("signing.readiness", in: unverified)?.status, .notChecked)

        let strictPassWithoutCMS = AppCompatibilityPassport.SigningEvidence(
            identityReference: "public-cert-sha256", profileUUID: "profile-uuid",
            profileCMSVerified: true, codeCMSVerified: false,
            eligibility: .passedByStrictPipeline)
        let stillNotReady = try service.refresh(
            from: report, signing: strictPassWithoutCMS, persist: false)
        XCTAssertNotEqual(
            finding("signing.readiness", in: stillNotReady)?.status, .verifiedCompatible)

        let image = CodeSignatureImageReport(
            id: "Payload/Demo.app/Demo", structureDetected: true,
            cmsSignatureVerified: false, diagnostic: "Fixture CMS failure")
        let imageJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode([image]))
        let withUnverifiedImage = try replacing(
            report, changes: ["codeSignatureImages": imageJSON])
        let imagePassport = try service.refresh(from: withUnverifiedImage, persist: false)
        XCTAssertEqual(
            finding("signature.cms.Payload/Demo.app/Demo", in: imagePassport)?.status,
            .blocked)
    }

    func testExpiredUnverifiedProfileAndBundleCoverageMismatchBlock() throws {
        let base = try makeReport(bundleID: "com.example.profile")
        let expired = try replacing(base, profile: profileSummary(
            expiry: Date(timeIntervalSince1970: 1), verified: false,
            coversMain: false, appIdentifier: "TEAM.com.other"))
        let passport = try AppCompatibilityPassportService(directoryURL: temporaryDirectory()).refresh(
            from: expired, now: Date(timeIntervalSince1970: 2), persist: false)
        XCTAssertEqual(finding("profile.expiry", in: passport)?.status, .blocked)
        XCTAssertEqual(finding("profile.cms", in: passport)?.status, .blocked)
        XCTAssertEqual(finding("profile.main-bundle", in: passport)?.status, .blocked)

        let unknownDeviceReport = try replacing(base, profile: profileSummary(
            expiry: Date(timeIntervalSince1970: 50_000), verified: true,
            coversMain: true, appIdentifier: "TEAM.com.example.profile"))
        let unknownDevice = try AppCompatibilityPassportService(
            directoryURL: temporaryDirectory()).refresh(
                from: unknownDeviceReport, now: Date(timeIntervalSince1970: 1_000),
                persist: false)
        XCTAssertEqual(finding("profile.device", in: unknownDevice)?.status, .unknown)
    }

    func testPreflightStructuralFindingsAreBlockers() throws {
        let base = try makeReport(bundleID: "com.example.preflight")
        let invalid = try replacing(base, changes: [
            "structuralFindings": [["id": "missingExecutable", "message": "Executable is missing."]],
        ])
        let passport = try AppCompatibilityPassportService(directoryURL: temporaryDirectory())
            .refresh(from: invalid, persist: false)
        XCTAssertEqual(finding("integrity.findings", in: passport)?.status, .blocked)
    }

    func testEntitlementMismatchIsBlockedWithoutPersistingValues() throws {
        let base = try makeReport(bundleID: "com.example.entitlements")
        let mismatched = try replacing(base, changes: [
            "entitlementDifferenceKeys": ["aps-environment"],
        ])
        let passport = try AppCompatibilityPassportService(directoryURL: temporaryDirectory())
            .refresh(from: mismatched, persist: false)
        XCTAssertEqual(
            finding("entitlement.mismatch.aps-environment", in: passport)?.status,
            .blocked)
        XCTAssertFalse(passport.exportJSON.contains("production"))
    }

    func testPersistenceRefreshAndDeviceOrDigestInvalidation() throws {
        let directory = temporaryDirectory()
        let service = AppCompatibilityPassportService(directoryURL: directory)
        let reportA = try makeReport(
            bundleID: "com.example.cache", minimumOS: "17.0")
        let deviceA = AppCompatibilityPassport.DeviceFacts(osVersion: "18.0")
        let first = try service.refresh(from: reportA, device: deviceA)
        XCTAssertEqual(service.cached(for: reportA, device: deviceA), first)
        let changedMetadata = try replacing(reportA, changes: ["displayName": "Edited metadata"])
        XCTAssertNil(service.cached(for: changedMetadata, device: deviceA),
            "Changed inspected metadata must invalidate even when a digest is retained.")
        let selectedProfile = AppCompatibilityPassport.SigningEvidence(
            identityReference: "certificate-a", profileUUID: "profile-a",
            profileCMSVerified: true)
        _ = try service.refresh(from: reportA, device: deviceA, signing: selectedProfile)
        XCTAssertNil(service.cached(
            for: reportA, device: deviceA,
            signing: AppCompatibilityPassport.SigningEvidence(
                identityReference: "certificate-b", profileUUID: "profile-b",
                profileCMSVerified: true)),
            "Changed signing identity or profile evidence must invalidate the cache.")
        XCTAssertNil(
            service.cached(for: reportA, device: .init(osVersion: "16.0")),
            "A changed device assessment must invalidate the persisted report.")

        let reportB = try makeReport(
            bundleID: "com.example.cache", minimumOS: "18.0")
        XCTAssertNotEqual(reportA.packageSHA256, reportB.packageSHA256)
        XCTAssertNil(
            service.cached(for: reportB, device: deviceA),
            "A new content digest must never reuse a stale passport.")
        let second = try service.refresh(from: reportB, device: deviceA)
        XCTAssertEqual(service.cached(for: reportB, device: deviceA), second)
        XCTAssertFalse(second.exportJSON.contains("privateKey"))
        XCTAssertFalse(second.exportJSON.contains("PKCS#12"))
    }

    func testCacheExpiresWhenProfileValidityChangesWithTime() throws {
        let base = try makeReport(bundleID: "com.example.time")
        let expiry = Date(timeIntervalSince1970: 20_000)
        let withProfile = try replacing(base, profile: profileSummary(
            expiry: expiry, verified: true, coversMain: true,
            appIdentifier: "TEAM.com.example.time"))
        let service = AppCompatibilityPassportService(directoryURL: temporaryDirectory())
        _ = try service.refresh(from: withProfile, now: Date(timeIntervalSince1970: 10_000))
        XCTAssertNotNil(service.cached(for: withProfile, now: Date(timeIntervalSince1970: 15_000)))
        XCTAssertNil(service.cached(for: withProfile, now: Date(timeIntervalSince1970: 21_000)))
    }

    private func finding(
        _ id: String, in passport: AppCompatibilityPassport
    ) -> AppCompatibilityPassport.Finding? {
        passport.findings.first { $0.id == id }
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("compatibility-passport-\(UUID().uuidString)", isDirectory: true)
    }

    private func makeReport(
        bundleID: String,
        minimumOS: String? = nil,
        families: [Int]? = nil
    ) throws -> IPAInspectionReport {
        var info: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleDisplayName": "Passport fixture",
            "CFBundleExecutable": "Demo",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        ]
        if let minimumOS { info["MinimumOSVersion"] = minimumOS }
        if let families { info["UIDeviceFamily"] = families }
        let plist = try PropertyListSerialization.data(
            fromPropertyList: info, format: .xml, options: 0)
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/Demo.app/Info.plist", data: plist)
        try writer.addFile(path: "Payload/Demo.app/Demo", data: Data([0x01, 0x02, 0x03]))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("passport-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let inspected = try IPAInspectionService().inspect(url)
        // Synthetic architecture evidence lets this test exercise the evaluator
        // independently of constructing a Mach-O fixture.
        let encoded = try JSONEncoder().encode(inspected)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["architectures"] = ["arm64"]
        return try JSONDecoder().decode(
            IPAInspectionReport.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func profileSummary(
        expiry: Date, verified: Bool, coversMain: Bool, appIdentifier: String
    ) -> [String: Any] {
        [
            "name": "Fixture profile", "uuid": "profile-uuid",
            "teamIdentifiers": ["TEAM"], "applicationIdentifier": appIdentifier,
            "applicationIdentifierPrefixes": ["TEAM"],
            "expirationDate": expiry.timeIntervalSinceReferenceDate,
            "provisionedDeviceCount": 1, "provisionsAllDevices": false,
            "signatureVerified": verified, "coversMainBundle": coversMain,
            "developerCertificateSHA256": [], "entitlementKeys": [],
        ]
    }

    private func replacing(
        _ report: IPAInspectionReport,
        profile: [String: Any]? = nil,
        changes: [String: Any] = [:]
    ) throws -> IPAInspectionReport {
        let encoded = try JSONEncoder().encode(report)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for (key, value) in changes { object[key] = value }
        if let profile { object["embeddedProfile"] = profile }
        return try JSONDecoder().decode(
            IPAInspectionReport.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
