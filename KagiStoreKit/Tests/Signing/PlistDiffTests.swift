//
//  PlistDiffTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Plist comparison used by entitlements and metadata diagnostics.
final class PlistDiffTests: XCTestCase {
    func testMatchMissingAndDiffers() {
        let reference = ["a": "one", "b": 2 as Any]

        XCTAssertEqual(
            PlistDiff.match(
                key: "a", value: "one",
                against: reference), .matches)
        XCTAssertEqual(
            PlistDiff.match(
                key: "a", value: "two",
                against: reference), .differs)
        XCTAssertEqual(
            PlistDiff.match(
                key: "zz", value: "x",
                against: reference), .missing)
    }

    func testNestedContainersCompareByValue() {
        let reference: [String: Any] = ["list": ["x", "y"], "map": ["k": 1]]
        XCTAssertEqual(
            PlistDiff.match(
                key: "list", value: ["x", "y"],
                against: reference), .matches)
        XCTAssertEqual(
            PlistDiff.match(
                key: "list", value: ["x"],
                against: reference), .matches)
        XCTAssertEqual(
            PlistDiff.match(
                key: "list", value: ["z"],
                against: reference), .differs)
        XCTAssertEqual(
            PlistDiff.match(
                key: "map", value: ["k": 1],
                against: reference), .matches)
        XCTAssertEqual(
            PlistDiff.match(
                key: "map", value: ["k": 2],
                against: reference), .differs)
    }

    func testTerminalWildcardIsAValueAwarePrefixGrant() {
        let grants: [String: Any] = [
            "com.apple.developer.ubiquity-container-identifiers": ["TEAM123.*"],
            "com.apple.security.application-groups": ["group.example.*", "group.shared"],
        ]
        XCTAssertEqual(
            PlistDiff.match(
                key: "com.apple.developer.ubiquity-container-identifiers",
                value: ["TEAM123.com.example.app"], against: grants),
            .matches)
        XCTAssertEqual(
            PlistDiff.match(
                key: "com.apple.security.application-groups",
                value: ["group.example.app"], against: grants),
            .matches)
        XCTAssertEqual(
            PlistDiff.match(
                key: "com.apple.security.application-groups",
                value: ["group.other.app"], against: grants),
            .differs)
    }

    func testKeychainGrantComparisonUsesProfileApplicationPrefix() {
        let grants: [String: Any] = ["keychain-access-groups": ["APPID12345.*"]]
        XCTAssertEqual(
            PlistDiff.match(
                key: "keychain-access-groups",
                value: ["TEAM123456.com.example.app"],
                against: grants,
                applicationIdentifierPrefix: "APPID12345"),
            .matches)
    }

    func testFalseBooleanDoesNotRequestAnEntitlementCapability() {
        XCTAssertEqual(
            PlistDiff.match(
                key: "com.example.optional-capability",
                value: false,
                against: [:]),
            .matches)
    }

    func testUnsupportedWildcardSyntaxIsNotReportedAsMatchOrMismatch() {
        let grants: [String: Any] = [
            "com.apple.developer.associated-domains": ["applinks:*.example.com"],
            "custom-capability": "prefix*suffix",
        ]
        XCTAssertEqual(
            PlistDiff.match(
                key: "com.apple.developer.associated-domains",
                value: ["applinks:shop.example.com"], against: grants),
            .unsupported)
        XCTAssertEqual(
            PlistDiff.match(
                key: "custom-capability",
                value: "prefix-value-suffix", against: grants),
            .unsupported)
    }

    func testFlaggedCountCountsNonMatchesAndIgnoresNilReference() {
        let reference = ["a": "one", "b": "two"]
        let candidate: [String: Any] = ["a": "one", "b": "changed", "c": "new"]

        XCTAssertEqual(
            PlistDiff.flaggedCount(
                in: candidate,
                against: reference), 2)
        XCTAssertEqual(
            PlistDiff.flaggedCount(
                in: candidate,
                against: nil), 0)
    }
}
