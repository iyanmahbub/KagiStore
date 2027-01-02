//
//  ProfileSelectionTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Provisioning-profile selection at the app boundary: the matcher picks
/// one profile per bundle identifier, prefers exact App IDs, honours the
/// earliest expiry, and refuses to leave a bundle uncovered.
///
/// Complements the kit's profile-matching tests with the selection
/// tiebreak, the per-bundle resolution map, and the uncovered error path.
final class ProfileSelectionTests: XCTestCase {
    private let future = Date().addingTimeInterval(60 * 60 * 24 * 30)
    private let sooner = Date().addingTimeInterval(60 * 60 * 24 * 10)

    private func entitlements(applicationIdentifier: String?) -> Data {
        var payload: [String: Any] = ["team-identifier": "TEAMID"]
        if let applicationIdentifier {
            payload["application-identifier"] = applicationIdentifier
        }
        return try! PropertyListSerialization.data(
            fromPropertyList: payload, format: .binary, options: 0)
    }

    private func profile(
        uuid: String,
        applicationIdentifier: String?,
        expires: Date
    ) -> ProvisioningProfile {
        ProvisioningProfile(
            name: "Profile \(uuid)",
            uuid: uuid,
            teamName: "Team",
            teamIdentifiers: ["TEAMID"],
            applicationIdentifierPrefixes: ["TEAMID"],
            appName: nil,
            creationDate: nil,
            expirationDate: expires,
            entitlementsData: entitlements(
                applicationIdentifier: applicationIdentifier),
            developerCertificates: [],
            provisionedDevices: nil,
            provisionsAllDevices: false,
            rawData: Data("profile-\(uuid)".utf8),
            signatureVerified: true)
    }

    // MARK: - Selection

    func testEarliestExpiryWinsTiebreak() {
        let later = profile(
            uuid: "L", applicationIdentifier: "TEAMID.com.example.app",
            expires: future)
        let earlier = profile(
            uuid: "E", applicationIdentifier: "TEAMID.com.example.app",
            expires: sooner)
        let matcher = ProfileMatcher(profiles: [later, earlier])
        XCTAssertEqual(
            matcher.covering("com.example.app")?.uuid, "E",
            "two equally exact profiles resolve to the earliest expiry")
    }

    func testExactAppIdBeatsAWildcardEvenWhenTheWildcardExpiresFirst() {
        let wildcard = profile(
            uuid: "W", applicationIdentifier: "TEAMID.*",
            expires: sooner)
        let exact = profile(
            uuid: "X", applicationIdentifier: "TEAMID.com.example.app",
            expires: future)
        let matcher = ProfileMatcher(profiles: [wildcard, exact])
        XCTAssertEqual(matcher.covering("com.example.app")?.uuid, "X")
        // The wildcard still covers a different bundle in the team.
        XCTAssertEqual(matcher.covering("com.other.app")?.uuid, "W")
    }

    func testForeignSeedsAndMalformedIdentifiersCoverNothing() {
        // Coverage is scoped to the profile's own application-identifier
        // seed and byte-exact below it; a profile for another app under
        // another seed never reaches this bundle.
        let foreign = profile(
            uuid: "F",
            applicationIdentifier: "OTHERTEAM.com.other.app",
            expires: future)
        let nameless = profile(
            uuid: "N", applicationIdentifier: nil,
            expires: future)
        let matcher = ProfileMatcher(profiles: [foreign, nameless])
        XCTAssertNil(
            matcher.covering("com.example.app"),
            "a profile only covers bundles under its own App ID")
        XCTAssertNil(
            matcher.covering("com.example.app2"),
            "coverage is byte-exact, not a prefix match")
        XCTAssertEqual(
            matcher.covering("com.other.app")?.uuid, "F",
            "the profile still covers its own bundle")
    }

    // MARK: - validate

    func testValidateResolvesEachBundleIndependently() throws {
        let main = profile(
            uuid: "MAIN",
            applicationIdentifier: "TEAMID.com.example.app",
            expires: future)
        let widgetProfile = profile(
            uuid: "EXT",
            applicationIdentifier: "TEAMID.com.example.app.widget",
            expires: future)
        let matcher = ProfileMatcher(profiles: [main, widgetProfile])

        let resolved = try matcher.validate(
            mainIdentifier: "com.example.app",
            extensionIdentifiers: ["com.example.app.widget"])
        XCTAssertEqual(resolved.count, 2)
        XCTAssertEqual(resolved["com.example.app"]?.uuid, "MAIN")
        XCTAssertEqual(
            resolved["com.example.app.widget"]?.uuid, "EXT",
            "the main app's profile never authorizes an extension")
    }

    func testValidateNamesTheUncoveredBundle() {
        let main = profile(
            uuid: "MAIN",
            applicationIdentifier: "TEAMID.com.example.app",
            expires: future)
        let matcher = ProfileMatcher(profiles: [main])
        XCTAssertThrowsError(
            try matcher.validate(
                mainIdentifier: "com.example.app",
                extensionIdentifiers: ["com.example.app.widget"])
        ) { error in
            XCTAssertEqual(
                error as? ProfileMatcher.MatchError,
                .uncovered(identifier: "com.example.app.widget"))
        }
    }

    func testExpiredProfilesNeverEnterThePool() {
        let expired = profile(
            uuid: "OLD",
            applicationIdentifier: "TEAMID.com.example.app",
            expires: Date().addingTimeInterval(-60))
        let matcher = ProfileMatcher(profiles: [expired])
        XCTAssertNil(matcher.covering("com.example.app"))
        XCTAssertThrowsError(
            try matcher.validate(
                mainIdentifier: "com.example.app", extensionIdentifiers: []))
    }
}
