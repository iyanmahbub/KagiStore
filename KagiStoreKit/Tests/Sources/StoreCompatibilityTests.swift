//
//  StoreCompatibilityTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// The publisher's OS window, and the wrapper a feed can arrive inside.
final class StoreCompatibilityTests: XCTestCase {
    func testVersionComponentsAreNumericPerComponent() {
        XCTAssertEqual(StoreCompatibility.components(of: "17.0.1"), [17, 0, 1])
        XCTAssertEqual(StoreCompatibility.components(of: "16"), [16])
        XCTAssertNil(StoreCompatibility.components(of: "beta"))
        // 1.10 is newer than 1.9: string comparison would say the opposite.
        XCTAssertEqual(
            StoreCompatibility.compare([1, 10], [1, 9]), .orderedDescending)
        XCTAssertEqual(StoreCompatibility.compare([17, 0], [17, 0, 0]), .orderedSame)
    }

    func testAFloorAboveTheDeviceBlocksInstall() {
        let verdict = StoreCompatibility.evaluate(
            minimumOSVersion: "18.0", maximumOSVersion: nil, deviceVersion: "17.5")
        XCTAssertEqual(verdict, .needsNewerOS(minimum: "18.0", device: "17.5"))
        XCTAssertTrue(verdict.blocksInstall)
        XCTAssertEqual(
            verdict.warning, "This app needs iOS 18.0 or later; this device runs iOS 17.5.")
    }

    func testACeilingBelowTheDeviceWarnsWithoutRefusing() {
        let verdict = StoreCompatibility.evaluate(
            minimumOSVersion: "14.0", maximumOSVersion: "16.4", deviceVersion: "17.5")
        XCTAssertEqual(verdict, .builtForOlderOS(maximum: "16.4", device: "17.5"))
        // Apple does not enforce a ceiling; the storefront warns and lets it pass.
        XCTAssertFalse(verdict.blocksInstall)
        XCTAssertNotNil(verdict.warning)
    }

    func testInsideTheWindowIsSilent() {
        let verdict = StoreCompatibility.evaluate(
            minimumOSVersion: "15.0", maximumOSVersion: "18.0", deviceVersion: "17.5")
        XCTAssertEqual(verdict, .compatible)
        XCTAssertNil(verdict.warning)
    }

    func testMissingWindowIsCompatible() {
        XCTAssertEqual(
            StoreCompatibility.evaluate(
                minimumOSVersion: nil, maximumOSVersion: nil, deviceVersion: "17.5"),
            .compatible)
    }

    // MARK: - Wrapped feeds

    func testTheEsignSourceWrapperIsNamed() throws {
        let wrapped = Data("{\"source\":\"source[QUJDREVGR0g=]\"}".utf8)
        let envelope = try XCTUnwrap(EncryptedRepositoryEnvelope.detect(in: wrapped))
        XCTAssertEqual(envelope.kind, .esignSourceWrapper)
        XCTAssertGreaterThan(envelope.payloadBytes, 0)
        XCTAssertTrue(envelope.message.contains("eSign encrypted feed"))
    }

    func testAPlainObjectWithOnlySourceIsAlsoNamed() throws {
        let wrapped = Data("{\"source\":\"AAAA\"}".utf8)
        let envelope = try XCTUnwrap(EncryptedRepositoryEnvelope.detect(in: wrapped))
        XCTAssertEqual(envelope.kind, .esignJSONWrapper)
    }

    func testARealFeedIsNotAnEnvelope() {
        let feed = Data(
            """
            {"name":"Example","apps":[{"bundleIdentifier":"a.b","versions":[]}]}
            """.utf8)
        XCTAssertNil(EncryptedRepositoryEnvelope.detect(in: feed))
    }

    // MARK: - AltSource appPermissions

    func testEntitlementKeysComeFromAltSourceAppPermissions() {
        let permissions: [Any] = [
            [
                "entitlements": [
                    "com.apple.security.application-groups": ["group.a"],
                    "aps-environment": "production",
                ],
                "privacy": ["NSPhotoLibraryUsageDescription": "Photos"],
            ]
        ]
        XCTAssertEqual(
            RepositoryApp.entitlementKeys(in: permissions),
            ["aps-environment", "com.apple.security.application-groups"])
        XCTAssertEqual(RepositoryApp.entitlementKeys(in: nil), [])
        XCTAssertEqual(RepositoryApp.entitlementKeys(in: ["not a dictionary"]), [])
    }
}
