// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class SigningEntitlementsTests: XCTestCase {
    func testMalformedProvisioningProfileCannotProduceSigningEntitlements() {
        XCTAssertThrowsError(try SigningEntitlements.data(
            profileData: Data("not a provisioning profile".utf8),
            bundleIdentifier: "com.example.fixture"
        )) { error in
            guard let parseError = error as? MobileProvisionParser.ParseError else {
                XCTFail("Unexpected profile parsing error: \(error)")
                return
            }
            if case .missingPropertyList = parseError { return }
            XCTFail("Expected missing embedded plist, got \(parseError)")
        }
    }

    func testExplicitProfileAppIDProvidesDefaultBundleIdentifier() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.com.example.profiled",
            entitlements: ["application-identifier": "TEAM123456.com.example.profiled"]
        )

        XCTAssertEqual(
            try MobileProvisionParser.explicitBundleIdentifier(from: profile),
            "com.example.profiled"
        )
    }

    func testWildcardProfileDoesNotOverrideSourceBundleIdentifier() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            entitlements: ["application-identifier": "TEAM123456.*"]
        )

        XCTAssertNil(try MobileProvisionParser.explicitBundleIdentifier(from: profile))
    }

    func testWildcardProfileProducesConcreteApplicationIdentifierAndAuthorizesCustomValues() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            entitlements: [
                "application-identifier": "TEAM123456.*",
                "com.apple.developer.team-identifier": "TEAM123456",
                "com.apple.security.application-groups": ["group.example.shared"],
                "get-task-allow": true
            ]
        )
        let customEntitlements = try plistXML([
            "com.apple.security.application-groups": ["group.example.shared"],
            "get-task-allow": true
        ])

        let data = try SigningEntitlements.data(
            profileData: profile,
            customEntitlementsXML: customEntitlements,
            bundleIdentifier: "com.example.reader"
        )
        let resolved = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]

        XCTAssertEqual(resolved?["application-identifier"] as? String, "TEAM123456.com.example.reader")
        XCTAssertEqual(resolved?["com.apple.developer.team-identifier"] as? String, "TEAM123456")
        XCTAssertEqual(resolved?["com.apple.security.application-groups"] as? [String], ["group.example.shared"])
        XCTAssertEqual(resolved?["get-task-allow"] as? Bool, true)
    }

    func testCustomEntitlementNotGrantedByProfileIsRejected() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            entitlements: [
                "application-identifier": "TEAM123456.*",
                "com.apple.security.application-groups": ["group.example.shared"]
            ]
        )
        let customEntitlements = try plistXML([
            "com.apple.security.application-groups": ["group.example.shared", "group.attacker.private"]
        ])

        XCTAssertThrowsError(try SigningEntitlements.data(
            profileData: profile,
            customEntitlementsXML: customEntitlements,
            bundleIdentifier: "com.example.reader"
        )) { error in
            XCTAssertEqual(
                error as? SigningEntitlements.ValidationError,
                .unauthorizedAppGroup("group.attacker.private")
            )
        }
    }

    func testKeychainAccessGroupsAreRestrictedToProfilePatterns() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            entitlements: [
                "application-identifier": "TEAM123456.*",
                "keychain-access-groups": [
                    "TEAM123456.com.example.*",
                    "TEAM123456.com.example.shared"
                ]
            ]
        )
        let authorizedCustomEntitlements = try plistXML([
            "keychain-access-groups": [
                "TEAM123456.com.example.reader",
                "TEAM123456.com.example.shared"
            ]
        ])
        let resolvedData = try SigningEntitlements.data(
            profileData: profile,
            customEntitlementsXML: authorizedCustomEntitlements,
            bundleIdentifier: "com.example.reader"
        )
        let resolved = try PropertyListSerialization.propertyList(from: resolvedData, format: nil) as? [String: Any]
        XCTAssertEqual(
            resolved?["keychain-access-groups"] as? [String],
            ["TEAM123456.com.example.reader", "TEAM123456.com.example.shared"]
        )

        let unauthorizedCustomEntitlements = try plistXML([
            "keychain-access-groups": ["TEAM123456.com.attacker.reader"]
        ])
        XCTAssertThrowsError(try SigningEntitlements.data(
            profileData: profile,
            customEntitlementsXML: unauthorizedCustomEntitlements,
            bundleIdentifier: "com.example.reader"
        )) { error in
            XCTAssertEqual(
                error as? SigningEntitlements.ValidationError,
                .unauthorizedEntitlement("keychain-access-groups")
            )
        }
    }

    func testAppGroupMustMatchTheExactIdentifierPatternAndBeProfileAuthorized() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            entitlements: [
                "application-identifier": "TEAM123456.*",
                "com.apple.security.application-groups": ["group.example.allowed"]
            ]
        )
        for group in ["group.example.not-authorized", "group.example.bad_name"] {
            let custom = try plistXML(["com.apple.security.application-groups": [group]])
            XCTAssertThrowsError(try SigningEntitlements.data(
                profileData: profile,
                customEntitlementsXML: custom,
                bundleIdentifier: "com.example.reader"
            )) { error in
                XCTAssertEqual(error as? SigningEntitlements.ValidationError, .unauthorizedAppGroup(group))
            }
        }
        XCTAssertFalse(MobileProvisionParser.isValidAppGroupIdentifier("group.example.bad_name"))
        XCTAssertTrue(MobileProvisionParser.isValidAppGroupIdentifier("group.example.valid-1"))
    }

    func testProfileApplicationIdentifierMustAuthorizeFinalBundleIdentifier() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.com.example.original",
            entitlements: ["application-identifier": "TEAM123456.com.example.original"]
        )

        XCTAssertThrowsError(try SigningEntitlements.data(
            profileData: profile,
            bundleIdentifier: "com.example.clone"
        )) { error in
            XCTAssertEqual(
                error as? SigningEntitlements.ValidationError,
                .applicationIdentifierMismatch(
                    pattern: "TEAM123456.com.example.original",
                    bundleIdentifier: "com.example.clone"
                )
            )
        }
    }

    func testExtensionProfileMustBeCurrentAndProvisionTheDevice() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.com.example.extension",
            entitlements: ["application-identifier": "TEAM123456.com.example.extension"]
        )

        XCTAssertNoThrow(try SigningEntitlements.validateProfile(
            profile,
            bundleIdentifier: "com.example.extension",
            deviceUDID: "00008110-0011223344556677"
        ))
        XCTAssertThrowsError(try SigningEntitlements.validateProfile(
            profile,
            bundleIdentifier: "com.example.extension",
            deviceUDID: "00008110-9999999999999999"
        )) { error in
            XCTAssertEqual(error as? SigningEntitlements.ValidationError, .deviceNotProvisioned)
        }

        let expiredProfile = try makeProfile(
            applicationIdentifier: "TEAM123456.com.example.extension",
            entitlements: ["application-identifier": "TEAM123456.com.example.extension"],
            expirationDate: Date(timeIntervalSince1970: 1)
        )
        XCTAssertThrowsError(try SigningEntitlements.validateProfile(
            expiredProfile,
            bundleIdentifier: "com.example.extension",
            deviceUDID: nil
        )) { error in
            XCTAssertEqual(error as? SigningEntitlements.ValidationError, .profileExpired)
        }
    }

    func testProfileMustAuthorizeTheSigningCertificate() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            entitlements: ["application-identifier": "TEAM123456.*"],
            developerCertificates: [Data([0x01, 0x02, 0x03])]
        )

        XCTAssertNoThrow(try SigningEntitlements.validateCertificate(Data([0x01, 0x02, 0x03]), against: profile))
        XCTAssertThrowsError(try SigningEntitlements.validateCertificate(
            Data([0x04, 0x05]),
            against: profile
        )) { error in
            XCTAssertEqual(error as? SigningEntitlements.ValidationError, .certificateNotAuthorized)
        }
    }

    private func makeProfile(
        applicationIdentifier: String,
        entitlements: [String: Any],
        developerCertificates: [Data] = [Data([0x01, 0x02, 0x03])],
        expirationDate: Date = Date(timeIntervalSince1970: 2_000_000_000)
    ) throws -> Data {
        var resolvedEntitlements = entitlements
        resolvedEntitlements["application-identifier"] = applicationIdentifier
        let profile: [String: Any] = [
            "TeamIdentifier": ["TEAM123456"],
            "DeveloperCertificates": developerCertificates,
            "ProvisionedDevices": ["00008110-0011223344556677"],
            "ExpirationDate": expirationDate,
            "Entitlements": resolvedEntitlements
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    private func plistXML(_ value: [String: Any]) throws -> String {
        let data = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }
}
