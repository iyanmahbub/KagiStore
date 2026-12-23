//
//  ExtensionProfileMatchingTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// The critical provisioning rule at the app boundary: with no
/// covering profile, validation names the uncovered identifier — a
/// main-app profile alone never authorizes an extension.
final class ExtensionProfileMatchingTests: XCTestCase {
    func testEmptyMatcherCoversNothing() {
        let matcher = ProfileMatcher(profiles: [])
        XCTAssertNil(matcher.covering("com.example.app"))
    }

    func testValidateNamesTheUncoveredIdentifier() {
        let matcher = ProfileMatcher(profiles: [])
        XCTAssertThrowsError(
            try matcher.validate(
                mainIdentifier: "com.example.app",
                extensionIdentifiers: ["com.example.widget"])
        ) { error in
            guard case ProfileMatcher.MatchError.uncovered(let identifier) = error else {
                return XCTFail("expected uncovered, got \(error)")
            }
            XCTAssertEqual(identifier, "com.example.app")
        }
    }
}
