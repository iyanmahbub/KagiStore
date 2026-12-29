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
    func testLegacyApplicationPrefixIsIndependentFromTeamAndScopedWildcardCoverage() throws {
        let profile = makeProfile(
            appID: "OLDP123456.com.example.*",
            teams: ["TEAM123"],
            entitlementTeam: "TEAM123",
            applicationPrefixes: ["OLDP123456"])

        XCTAssertEqual(profile.applicationIdentifierPrefix, "OLDP123456")
        XCTAssertNotEqual(profile.applicationIdentifierPrefix, "TEAM123")
        XCTAssertTrue(profile.covers(bundleIdentifier: "com.example.widget"))
        XCTAssertFalse(profile.covers(bundleIdentifier: "com.other.widget"))
        XCTAssertTrue(SigningEligibility.teamMatches(identityTeam: "TEAM123", profile: profile))

        let resolved = try EntitlementsPolicy.resolve(
            profile: profile,
            bundleIdentifier: "com.example.widget")
        XCTAssertEqual(
            resolved["application-identifier"] as? String,
            "OLDP123456.com.example.widget")
        XCTAssertEqual(resolved["team-identifier"] as? String, "TEAM123")
    }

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

    func testExtensionEntitlementsUseItsOwnAppIDPrefixAndProfile() throws {
        let main = makeProfile(appID: "TEAM123.com.example.app")
        let extensionProfile = makeProfile(
            appID: "LEGACY1234.com.example.app.share",
            teams: ["TEAM123"],
            entitlementTeam: "TEAM123",
            applicationPrefixes: ["LEGACY1234"])

        let selected = try SigningEligibility.profile(
            for: "com.example.app.share",
            isMainBundle: false,
            mainProfile: main,
            extensionProfiles: [extensionProfile])
        let entitlements = try EntitlementsPolicy.resolve(
            profile: selected,
            bundleIdentifier: "com.example.app.share")

        XCTAssertEqual(
            entitlements["application-identifier"] as? String,
            "LEGACY1234.com.example.app.share")
        XCTAssertEqual(entitlements["team-identifier"] as? String, "TEAM123")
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

    func testInstallProfileProvisionerSelectsScopedWildcardUsingIndependentAppPrefix() {
        let scoped = makeProfile(
            appID: "OLDP123456.com.example.*",
            teams: ["TEAM123"],
            entitlementTeam: "TEAM123",
            applicationPrefixes: ["OLDP123456"])

        XCTAssertEqual(
            ProfileProvisioner.bestMatch(in: [scoped], for: "com.example.widget")?.uuid,
            scoped.uuid)
        XCTAssertNil(
            ProfileProvisioner.bestMatch(in: [scoped], for: "com.other.widget"))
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

    func testProfilesAreNotUsableBeforeTheirCreationDate() {
        let future = makeProfile(
            appID: "TEAM123.com.example.app",
            creationDate: Date().addingTimeInterval(3600))
        let matcher = ProfileMatcher(profiles: [future])

        XCTAssertNil(matcher.covering("com.example.app"))
        XCTAssertTrue(
            ProfileMatcher.mismatchExplanation(
                for: "com.example.app", among: [future]
            ).contains("not valid until"))
    }

    func testAppexsFilenameLikeNameDoesNotAuthorizeAnotherBundleIdentifier() {
        // A profile for a bundle ID that resembles an extension's filename
        // is not a substitute for a profile covering the extension's actual
        // CFBundleIdentifier.
        let filenameLikeProfile = makeProfile(
            appID: "TEAM123.com.example.app.Widget")

        XCTAssertNil(
            ProfileMatcher(profiles: [filenameLikeProfile])
                .covering("com.example.app.widget"))
    }

    func testMismatchExplanationNamesExtensionAndUnverifiedProfile() {
        let extensionID = "com.example.app.share"
        let profile = makeProfile(
            appID: "TEAM123.\(extensionID)",
            verified: false)

        XCTAssertEqual(
            ProfileMatcher.mismatchExplanation(for: extensionID, among: [profile]),
            "Profiles covering \(extensionID) cannot authorize it: "
                + "Test Profile (CMS signature or Apple trust chain is unverified).")
    }

    func testMismatchExplanationDistinguishesNoBundleCoverage() {
        let profile = makeProfile(appID: "TEAM123.com.example.app")

        XCTAssertEqual(
            ProfileMatcher.mismatchExplanation(
                for: "com.example.app.share", among: [profile]),
            "No imported provisioning profile covers bundle identifier com.example.app.share. "
                + "Available profile App IDs: Test Profile [TEAM123.com.example.app].")
    }

    func testMismatchExplanationKeepsEmptyProfileMessageConcise() {
        XCTAssertEqual(
            ProfileMatcher.mismatchExplanation(
                for: "com.example.app.share", among: []),
            "No imported provisioning profile covers bundle identifier com.example.app.share.")
    }

    func testExplicitExtensionProfileSelectionResolvesAmbiguousCurrentMatches() throws {
        let extensionID = "com.example.app.widget"
        let first = makeProfile(
            appID: "TEAM123.\(extensionID)",
            uuid: "first-profile")
        let selected = makeProfile(
            appID: "TEAM123.\(extensionID)",
            uuid: "selected-profile")
        let main = makeProfile(appID: "TEAM123.com.example.app")

        let resolved = try SigningEligibility.profile(
            for: extensionID,
            isMainBundle: false,
            mainProfile: main,
            extensionProfiles: [first, selected],
            selectedUUID: selected.uuid)
        XCTAssertEqual(resolved.uuid, selected.uuid)
    }

    func testExplicitExtensionSelectionCannotChooseExpiredOrNonCoveringProfile() {
        let extensionID = "com.example.app.widget"
        let expired = makeProfile(
            appID: "TEAM123.\(extensionID)",
            expires: Date().addingTimeInterval(-60),
            uuid: "expired-profile")
        let main = makeProfile(appID: "TEAM123.com.example.app")

        XCTAssertThrowsError(
            try SigningEligibility.profile(
                for: extensionID,
                isMainBundle: false,
                mainProfile: main,
                extensionProfiles: [expired],
                selectedUUID: expired.uuid))
    }

    func testSigningProfileFailureReportsAppIDMismatchInsteadOfDroppingExtension() {
        let main = makeProfile(appID: "TEAM123.com.example.app")
        let unrelated = makeProfile(appID: "TEAM123.com.other.app")

        XCTAssertThrowsError(
            try SigningEligibility.profile(
                for: "com.example.app.share",
                isMainBundle: false,
                mainProfile: main,
                extensionProfiles: [unrelated])
        ) { error in
            guard let storeError = error as? StoreError,
                case .profileUnavailable(let detail) = storeError
            else {
                return XCTFail("expected a profile mismatch diagnostic, got \(error)")
            }
            XCTAssertTrue(detail.contains("com.example.app.share"), detail)
            XCTAssertTrue(detail.contains("TEAM123.com.other.app"), detail)
        }
    }

    // MARK: - Fixtures

    private func makeProfile(
        appID: String,
        expires: Date = Date().addingTimeInterval(30 * 86_400),
        devices: [String]? = nil,
        allDevices: Bool = false,
        creationDate: Date? = nil,
        uuid: String = "00000000-0000-0000-0000-000000000001",
        teams: [String] = ["TEAM123"],
        entitlementTeam: String? = "TEAM123",
        verified: Bool = true,
        applicationPrefixes: [String]? = nil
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
            uuid: uuid,
            teamName: "Example Team",
            teamIdentifiers: teams,
            applicationIdentifierPrefixes: applicationPrefixes ?? [
                String(appID.prefix { $0 != "." })
            ],
            appName: nil,
            creationDate: creationDate,
            expirationDate: expires,
            entitlementsData: data,
            developerCertificates: [],
            provisionedDevices: devices,
            provisionsAllDevices: allDevices,
            rawData: Data(),
            signatureVerified: verified)
    }
}
