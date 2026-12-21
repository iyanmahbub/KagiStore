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
