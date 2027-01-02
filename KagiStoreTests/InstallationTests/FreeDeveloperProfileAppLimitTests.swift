//
//  FreeDeveloperProfileAppLimitTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// The device-side free-profile app limit: recognised, its named apps recovered,
/// and reported as a slot problem rather than a signing problem.
///
/// The fixtures reproduce the wording `installd` prints. They use invented
/// bundle identifiers and team identifiers so nothing here depends on a
/// particular device, account, or historical support report.
final class FreeDeveloperProfileAppLimitTests: XCTestCase {
    private let teamA = "A1B2C3D4E5"
    private let teamB = "F6G7H8J9K0"

    /// A refusal that names three apps, laid out the way the device prints it.
    private var threeAppMessage: String {
        """
        error: install failed: error: Install failed
        Application verification failed: This device has reached the maximum number \
        of installed apps using a free developer profile: {(
        "\(teamA).com.example.first",
        "\(teamB).com.example.second",
        "\(teamA).com.example.third"
        )}
        """
    }

    func testRecoversTheAppsHoldingTheSlots() {
        let limit = FreeDeveloperProfileAppLimit.parse(from: threeAppMessage)
        XCTAssertNotNil(limit)
        XCTAssertEqual(
            limit?.occupiedBundleIdentifiers,
            ["com.example.first", "com.example.second", "com.example.third"])
        XCTAssertEqual(
            limit?.occupiedApplicationIdentifiers,
            [
                "\(teamA).com.example.first",
                "\(teamB).com.example.second",
                "\(teamA).com.example.third",
            ])
    }

    func testMarkerMatchIgnoresCase() {
        let message =
            "THIS DEVICE HAS REACHED THE MAXIMUM NUMBER OF INSTALLED APPS "
            + "USING A FREE DEVELOPER PROFILE: {(\"\(teamA).com.example.only\")}"
        XCTAssertEqual(
            FreeDeveloperProfileAppLimit.parse(from: message)?.occupiedBundleIdentifiers,
            ["com.example.only"])
    }

    func testGuidanceNamesTheAppsAndAsksForRemoval() {
        let guidance = FreeDeveloperProfileAppLimit.parse(from: threeAppMessage)?.guidance
        XCTAssertNotNil(guidance)
        XCTAssertTrue(guidance?.contains("three installed apps") == true)
        XCTAssertTrue(guidance?.contains("com.example.second") == true)
        XCTAssertTrue(guidance?.contains("Remove one") == true)
        // The package signed correctly; the guidance must not imply otherwise.
        XCTAssertFalse(guidance?.lowercased().contains("sign again") == true)
        XCTAssertFalse(guidance?.lowercased().contains("re-sign") == true)
    }

    func testLimitWithoutANamedSetIsStillRecognised() {
        let message =
            "Install failed: this device has reached the maximum number of "
            + "installed apps using a free developer profile."
        let limit = FreeDeveloperProfileAppLimit.parse(from: message)
        XCTAssertNotNil(limit)
        XCTAssertEqual(limit?.occupiedBundleIdentifiers, [])
        XCTAssertEqual(limit?.occupiedApplicationIdentifiers, [])
        XCTAssertTrue(limit?.guidance.contains("Remove an app") == true)
    }

    func testAnEmptySetNamesNoApps() {
        let message =
            "maximum number of installed apps using a free developer "
            + "profile: {()}"
        let limit = FreeDeveloperProfileAppLimit.parse(from: message)
        XCTAssertEqual(limit?.occupiedBundleIdentifiers, [])
    }

    func testUnrelatedTextIsNotRecognised() {
        XCTAssertNil(FreeDeveloperProfileAppLimit.parse(from: ""))
        XCTAssertNil(
            FreeDeveloperProfileAppLimit.parse(
                from: "The profile's application-identifier does not match"))
        XCTAssertNil(
            FreeDeveloperProfileAppLimit.parse(
                from: "This device is out of storage."))
        // A message about the *developer account's* App ID cap is a different
        // failure and must not be reported as the installed-app limit.
        XCTAssertNil(
            FreeDeveloperProfileAppLimit.parse(
                from: "The developer account hit its App ID limit."))
    }

    func testTeamPrefixIsRemovedOnlyWhenItIsATeamIdentifier() {
        let pairs: [(input: String, expected: String)] = [
            ("\(teamA).com.example.app", "com.example.app"),
            // Three-character prefix: part of the bundle identifier.
            ("com.example.app", "com.example.app"),
            // Nine characters, one short of a team identifier.
            ("A1B2C3D4E.com.example.app", "A1B2C3D4E.com.example.app"),
            // Eleven characters, one over.
            ("A1B2C3D4E5F.com.example.app", "A1B2C3D4E5F.com.example.app"),
            // Lower case is never a team identifier.
            ("a1b2c3d4e5.com.example.app", "a1b2c3d4e5.com.example.app"),
            // No dot at all.
            ("standalone", "standalone"),
            // Team prefix with nothing behind it is kept, not truncated away.
            ("\(teamA).", "\(teamA)."),
        ]
        for pair in pairs {
            XCTAssertEqual(
                FreeDeveloperProfileAppLimit.bundleIdentifier(
                    fromApplicationIdentifier: pair.input),
                pair.expected,
                "unexpected bundle identifier for \(pair.input)")
        }
    }

    func testDuplicateAppsAreReportedOnceInDeviceOrder() {
        let message =
            "maximum number of installed apps using a free developer "
            + "profile: {(\"\(teamA).com.example.app\", \"\(teamB).com.example.app\", "
            + "\"\(teamA).com.example.app\")}"
        let limit = FreeDeveloperProfileAppLimit.parse(from: message)
        XCTAssertEqual(limit?.occupiedBundleIdentifiers, ["com.example.app"])
        XCTAssertEqual(limit?.occupiedApplicationIdentifiers.count, 3)
    }

    func testQuotesWhitespaceAndNewlinesAreTrimmed() {
        let message =
            "maximum number of installed apps using a free developer "
            + "profile: {( \n  \"\(teamA).com.example.one\",\n\t\"\(teamB).com.example.two\"\n )}"
        let limit = FreeDeveloperProfileAppLimit.parse(from: message)
        XCTAssertEqual(
            limit?.occupiedBundleIdentifiers,
            ["com.example.one", "com.example.two"])
    }

    func testSuffixAfterTheClosingDelimiterIsIgnored() {
        let message =
            "maximum number of installed apps using a free developer "
            + "profile: {(\"\(teamA).com.example.app\")}\nUnderlying error: (null)"
        XCTAssertEqual(
            FreeDeveloperProfileAppLimit.parse(from: message)?.occupiedBundleIdentifiers,
            ["com.example.app"])
    }

    // MARK: - Downloads-list integration

    func testExplainerRoutesTheLimitBeforeTheKeywordTable() {
        let guidance = InstallFailureExplainer.guidance(for: threeAppMessage)
        XCTAssertEqual(
            guidance, FreeDeveloperProfileAppLimit.parse(from: threeAppMessage)?.guidance)
        XCTAssertTrue(guidance?.contains("com.example.first") == true)
    }

    func testExplainerKeepsExistingGuidanceForOtherFailures() {
        XCTAssertTrue(
            InstallFailureExplainer.guidance(
                for: "codesign failed: sealed resource is modified")?
                .contains("Re-download the package") == true)
        XCTAssertNil(InstallFailureExplainer.guidance(for: "Something nobody has seen"))
    }
}
