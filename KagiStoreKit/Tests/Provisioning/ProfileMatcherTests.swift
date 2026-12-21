//
//  ProfileMatcherTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Independent per-bundle profile matching: the main app and every
/// extension authorize on their own.
final class ProfileMatcherTests: XCTestCase {
    func testExactProfileBeatsWildcardForTheSameBundle() throws {
        let exact = makeProfile(appID: "TEAM123.com.example.app")
        let wildcard = makeProfile(appID: "TEAM123.*")
        let matcher = ProfileMatcher(profiles: [wildcard, exact])

        XCTAssertEqual(
            matcher.covering("com.example.app")?.applicationIdentifier,
            "TEAM123.com.example.app")
        // The wildcard still covers everything else.
        XCTAssertEqual(
            matcher.covering("com.example.widget")?.applicationIdentifier,
            "TEAM123.*")
    }

    func testMainProfileAloneDoesNotAuthorizeAnExtension() {
        // Only the main app's explicit profile exists; the extension
        // needs its own.
        let main = makeProfile(appID: "TEAM123.com.example.app")
        let matcher = ProfileMatcher(profiles: [main])

        XCTAssertNotNil(matcher.covering("com.example.app"))
        XCTAssertNil(matcher.covering("com.example.app.widget"))

        XCTAssertThrowsError(
            try matcher.validate(
                mainIdentifier: "com.example.app",
                extensionIdentifiers: ["com.example.app.widget"])
        ) { error in
            guard case ProfileMatcher.MatchError.uncovered(let identifier) = error else {
                return XCTFail("expected uncovered, got \(error)")
            }
            XCTAssertEqual(identifier, "com.example.app.widget")
        }
    }

    func testExtensionProfileAuthorizesItsOwnExtension() throws {
        let main = makeProfile(appID: "TEAM123.com.example.app")
        let widget = makeProfile(appID: "TEAM123.com.example.app.widget")
        let matcher = ProfileMatcher(profiles: [main, widget])

        let resolved = try matcher.validate(
            mainIdentifier: "com.example.app",
            extensionIdentifiers: ["com.example.app.widget"])

        XCTAssertEqual(
            resolved["com.example.app"]?.applicationIdentifier,
            "TEAM123.com.example.app")
        XCTAssertEqual(
            resolved["com.example.app.widget"]?.applicationIdentifier,
            "TEAM123.com.example.app.widget")
    }

    func testDuplicateExactProfilesAreRejectedAsAmbiguous() {
        let first = makeProfile(appID: "TEAM123.com.example.app")
        let second = makeProfile(appID: "TEAM123.com.example.app")
        let matcher = ProfileMatcher(profiles: [first, second])

        XCTAssertThrowsError(
            try matcher.validate(
                mainIdentifier: "com.example.app", extensionIdentifiers: [])
        ) { error in
            XCTAssertEqual(
                error as? ProfileMatcher.MatchError,
                .ambiguous(identifier: "com.example.app"))
        }
    }

    func testEachOfSeveralExtensionsMustHaveItsOwnCoverage() throws {
        let profiles = [
            makeProfile(appID: "TEAM123.com.example.app"),
            makeProfile(appID: "TEAM123.com.example.app.widget"),
        ]
        let matcher = ProfileMatcher(profiles: profiles)
        XCTAssertThrowsError(
            try matcher.validate(
                mainIdentifier: "com.example.app",
                extensionIdentifiers: ["com.example.app.widget", "com.example.app.share"])
        ) { error in
            XCTAssertEqual(
                error as? ProfileMatcher.MatchError,
                .uncovered(identifier: "com.example.app.share"))
        }
    }

    func testWildcardProfileCoversMainAndExtension() throws {
        let wildcard = makeProfile(appID: "TEAM123.*")
        let matcher = ProfileMatcher(profiles: [wildcard])

        let resolved = try matcher.validate(
            mainIdentifier: "com.example.app",
            extensionIdentifiers: ["com.example.app.widget", "com.example.app.watch"])

        XCTAssertEqual(resolved.count, 3)
        for profile in resolved.values {
            XCTAssertEqual(profile.applicationIdentifier, "TEAM123.*")
        }
    }

    func testSigningEligibilityAcceptsAnAuthorizingWildcardForAnExtension() throws {
        let main = makeProfile(appID: "TEAM123.com.example.app")
        let wildcard = makeProfile(appID: "TEAM123.*")

        let selected = try SigningEligibility.profile(
            for: "com.example.app.share",
            isMainBundle: false,
            mainProfile: main,
            extensionProfiles: [wildcard])

        XCTAssertEqual(selected.applicationIdentifier, "TEAM123.*")
    }

    func testSigningEligibilityPrefersExactExtensionProfile() throws {
        let main = makeProfile(appID: "TEAM123.com.example.app")
        let wildcard = makeProfile(appID: "TEAM123.*")
        let exact = makeProfile(appID: "TEAM123.com.example.app.share")

        let selected = try SigningEligibility.profile(
            for: "com.example.app.share",
            isMainBundle: false,
            mainProfile: main,
            extensionProfiles: [wildcard, exact])

        XCTAssertEqual(selected.applicationIdentifier, "TEAM123.com.example.app.share")
    }

    func testSigningEligibilityRejectsAmbiguousWildcardProfiles() {
        let main = makeProfile(appID: "TEAM123.com.example.app")
        let first = makeProfile(appID: "TEAM123.*")
        let second = makeProfile(appID: "TEAM123.*")

        XCTAssertThrowsError(
            try SigningEligibility.profile(
                for: "com.example.app.share",
                isMainBundle: false,
                mainProfile: main,
                extensionProfiles: [first, second]))
    }

    func testInstallProfileProvisionerRejectsDuplicateExactMatches() {
        let first = makeProfile(appID: "TEAM123.com.example.app")
        let second = makeProfile(appID: "TEAM123.com.example.app")
        XCTAssertNil(
            ProfileProvisioner.bestMatch(
                in: [first, second], for: "com.example.app"))
    }

    func testInstallProfileProvisionerDoesNotSelectUnrelatedWildcard() {
        let wrongTeam = makeProfile(
            appID: "OTHER.*", teams: ["OTHER"],
            entitlementTeam: "OTHER")
        XCTAssertNil(
            ProfileProvisioner.bestMatch(
                in: [wrongTeam], for: "com.example.app"))
    }

    func testSigningEligibilityRejectsMismatchedProfileTeams() {
        let aligned = makeProfile(appID: "TEAM123.com.example.app")
        XCTAssertTrue(
            SigningEligibility.teamMatches(
                identityTeam: "TEAM123",
                profile: aligned))

        let mismatchedList = makeProfile(
            appID: "TEAM123.com.example.app",
            teams: ["OTHER"])
        XCTAssertFalse(
            SigningEligibility.teamMatches(
                identityTeam: "TEAM123",
                profile: mismatchedList))

        let mismatchedAppID = makeProfile(appID: "OTHER.com.example.app")
        XCTAssertFalse(
            SigningEligibility.teamMatches(
                identityTeam: "TEAM123",
                profile: mismatchedAppID))

        let mismatchedEntitlement = makeProfile(
            appID: "TEAM123.com.example.app", entitlementTeam: "OTHER")
        XCTAssertFalse(
            SigningEligibility.teamMatches(
                identityTeam: "TEAM123",
                profile: mismatchedEntitlement))
    }

    func testDeviceEligibilityRequiresListedUDID() {
        let development = makeProfile(
            appID: "TEAM123.com.example.app",
            devices: ["0000-AAAA"])
        XCTAssertTrue(development.isEligible(forDeviceUDID: "0000-aaaa"))
        XCTAssertFalse(development.isEligible(forDeviceUDID: "0000-BBBB"))
        XCTAssertFalse(development.isEligible(forDeviceUDID: nil))

        let enterprise = makeProfile(
            appID: "TEAM123.com.example.app",
            allDevices: true)
        XCTAssertTrue(enterprise.isEligible(forDeviceUDID: nil))

        let distributionWithoutDeviceList = makeProfile(
            appID: "TEAM123.com.example.app")
        XCTAssertFalse(distributionWithoutDeviceList.isEligible(forDeviceUDID: nil))
        XCTAssertFalse(distributionWithoutDeviceList.isEligible(forDeviceUDID: "0000-AAAA"))
    }

    func testExpiredProfilesAreNeverChosen() {
        let expired = makeProfile(
            appID: "TEAM123.*",
            expires: Date().addingTimeInterval(-3600))
        let matcher = ProfileMatcher(profiles: [expired])
        XCTAssertNil(matcher.covering("com.example.app"))
    }

    // MARK: - Fixtures

    private func makeProfile(
        appID: String,
        expires: Date = Date().addingTimeInterval(30 * 86_400),
        devices: [String]? = nil,
        allDevices: Bool = false,
        teams: [String] = ["TEAM123"],
        entitlementTeam: String? = "TEAM123"
    ) -> ProvisioningProfile {
        var entitlements: [String: Any] = [
            "application-identifier": appID,
            "team-identifier": entitlementTeam ?? "",
        ]
        if let entitlementTeam {
            entitlements["com.apple.developer.team-identifier"] = entitlementTeam
        }
        let data = try! PropertyListSerialization.data(
            fromPropertyList: entitlements,
            format: .binary, options: 0)
        return ProvisioningProfile(
            name: "Test Profile",
            uuid: "00000000-0000-0000-0000-000000000001",
            teamName: "Example Team",
            teamIdentifiers: teams,
            appName: nil,
            creationDate: nil,
            expirationDate: expires,
            entitlementsData: data,
            developerCertificates: [],
            provisionedDevices: devices,
            provisionsAllDevices: allDevices,
            rawData: Data(),
            signatureVerified: true)
    }
}
