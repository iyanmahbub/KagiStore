//
//  UpdateDiscoveryTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class UpdateDiscoveryTests: XCTestCase {
    func testSemanticPrereleaseOrderingAndOriginalSpelling() {
        let alpha = VersionNumber("1.2.0-alpha.9")
        let beta = VersionNumber("1.2.0-beta.1")
        let release = VersionNumber("1.2.0+build.7")
        XCTAssertTrue(VersionNumber("1.2.3").isValid)
        XCTAssertTrue(alpha.isValid)
        XCTAssertTrue(alpha < beta)
        XCTAssertTrue(beta < release)
        XCTAssertEqual(release.rawValue, "1.2.0+build.7")
        XCTAssertEqual(VersionNumber("1.2"), VersionNumber("1.2.0"))
        XCTAssertTrue(VersionNumber("v1.2").isValid)
        XCTAssertEqual(VersionNumber("v1.2"), VersionNumber("1.2"))
        XCTAssertEqual(Set([VersionNumber("1.2"), VersionNumber("1.2.0")]).count, 1)
        XCTAssertEqual(VersionNumber("1.2.0+one"), VersionNumber("1.2.0+two"))
        XCTAssertFalse(VersionNumber("1..2").isValid)
        XCTAssertFalse(VersionNumber("01.2.3").isValid)
        XCTAssertFalse(VersionNumber("1.2.3-rc.01").isValid)
        XCTAssertFalse(VersionNumber("1.2.3+").isValid)
        XCTAssertFalse(VersionNumber("١.2.3").isValid)
        XCTAssertFalse(VersionNumber(" ").isValid)
    }

    func testVersionNumberCodableKeepsLegacyStoredShapeAndDecodesLegacyValues() throws {
        let encoded = try JSONEncoder().encode(VersionNumber("1.2.3-beta.2"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(object.keys), Set(["rawValue", "components", "preRelease"]))
        XCTAssertEqual(
            try JSONDecoder().decode(VersionNumber.self, from: encoded),
            VersionNumber("1.2.3-beta.2"))

        let legacy = Data(
            #"{"rawValue":"1.2.3","components":["1","2","3"],"preRelease":[]}"#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(VersionNumber.self, from: legacy),
            VersionNumber("1.2.3"))
    }

    func testDiscoveryUsesExactBundleAndDoesNotSuggestDowngrades() {
        let app = StoreApp(
            bundleIdentifier: "com.example.target", name: "Target",
            versions: [
                AppVersion(versionString: "1.9.0", links: [link("old")]),
                AppVersion(versionString: "2.0.0", links: [link("new")]),
            ])
        let wrongBundle = StoreApp(
            bundleIdentifier: "com.example.other", name: "Wrong",
            versions: [AppVersion(versionString: "99.0", links: [link("other")])])
        let catalog = SourceCatalog(sources: [source(apps: [app, wrongBundle])])
        let updates = UpdateDiscovery.candidates(
            bundleIdentifier: "com.example.target", currentVersion: "1.10.0",
            catalog: catalog)
        XCTAssertEqual(updates.candidates.map(\.version.versionString), ["2.0.0"])

        let noDowngrade = UpdateDiscovery.candidates(
            bundleIdentifier: "com.example.target", currentVersion: "3.0.0",
            catalog: catalog)
        XCTAssertTrue(noDowngrade.candidates.isEmpty)

        let invalidCurrent = UpdateDiscovery.candidates(
            bundleIdentifier: "com.example.target", currentVersion: "not-a-version",
            catalog: catalog)
        XCTAssertFalse(invalidCurrent.currentVersion.isValid)
        XCTAssertTrue(invalidCurrent.candidates.isEmpty)
    }

    func testPrereleaseChannelAndMalformedDuplicateMetadataStayExplicit() {
        let malformed = AppVersion(versionString: "2..0", links: [link("malformed")])
        let stable = AppVersion(
            versionString: "2.0.0", links: [link("stable")], channel: "stable")
        let beta = AppVersion(
            versionString: "2.1.0-beta.2", links: [link("beta")], channel: "beta")
        let olderBeta = AppVersion(
            versionString: "2.0.0-beta.3", links: [link("older-beta")], channel: "beta")
        let mislabeledPrerelease = AppVersion(
            versionString: "2.2.0-beta.1", links: [link("mislabeled")], channel: "stable")
        let appA = StoreApp(
            bundleIdentifier: "com.example.app", name: "App",
            versions: [malformed, stable, beta, olderBeta, mislabeledPrerelease])
        let appB = StoreApp(
            bundleIdentifier: "com.example.app", name: "Duplicate record",
            versions: [AppVersion(versionString: "2.0.0", links: [link("mirror")])])
        let catalog = SourceCatalog(sources: [source(apps: [appA, appB])])

        let all = UpdateDiscovery.candidates(
            bundleIdentifier: "com.example.app", currentVersion: "1.0.0",
            catalog: catalog)
        XCTAssertEqual(
            all.candidates.map(\.version.versionString),
            [
                "2.2.0-beta.1", "2.1.0-beta.2", "2.0.0", "2.0.0", "2.0.0-beta.3",
            ])
        XCTAssertEqual(all.invalidVersionCount, 1)
        XCTAssertTrue(all.hasDuplicateBundleRecords)
        XCTAssertTrue(all.hasAmbiguity)
        XCTAssertEqual(all.candidates.first?.channelLabel, "stable · prerelease")
        XCTAssertEqual(all.candidates[1].channelLabel, "beta")
        let latestPerChannel = UpdateDiscovery.latestCandidatesByChannel(all.candidates)
        XCTAssertFalse(latestPerChannel.contains { $0.version.versionString == "2.0.0-beta.3" })
        XCTAssertEqual(
            latestPerChannel.filter { $0.version.versionString == "2.0.0" }.count, 2)

        let stableOnly = UpdateDiscovery.candidates(
            bundleIdentifier: "com.example.app", currentVersion: "1.0.0",
            catalog: catalog, includePrereleases: false)
        XCTAssertFalse(stableOnly.candidates.contains { $0.version.channel == "beta" })
        let betaOnly = UpdateDiscovery.candidates(
            bundleIdentifier: "com.example.app", currentVersion: "1.0.0",
            catalog: catalog, channel: "beta")
        XCTAssertEqual(betaOnly.candidates.map(\.version.versionString), ["2.1.0-beta.2"])
        let stableChannel = UpdateDiscovery.candidates(
            bundleIdentifier: "com.example.app", currentVersion: "1.0.0",
            catalog: catalog, channel: "stable")
        XCTAssertEqual(stableChannel.candidates.map(\.version.versionString), ["2.0.0", "2.0.0"])
    }

    func testPreferredSourceRanksFirstOnlyAfterVersionAndChannelPrecedence() {
        let olderFeed = URL(string: "https://older.example/feed.json")!
        let preferredFeed = URL(string: "https://preferred.example/feed.json?token=temporary")!
        let otherFeed = URL(string: "https://other.example/feed.json")!
        let olderApp = StoreApp(
            bundleIdentifier: "com.example.pinned", name: "Pinned App",
            versions: [AppVersion(versionString: "2.0.0", links: [link("older")])])
        let preferredApp = StoreApp(
            bundleIdentifier: "com.example.pinned", name: "Pinned App",
            versions: [AppVersion(versionString: "3.0.0", links: [link("preferred")])])
        let otherApp = StoreApp(
            bundleIdentifier: "com.example.pinned", name: "Pinned App",
            versions: [AppVersion(versionString: "3.0.0", links: [link("other")])])
        let catalog = SourceCatalog(sources: [
            AppSource(id: olderFeed, name: "Older", apps: [olderApp]),
            AppSource(id: preferredFeed, name: "Preferred", apps: [preferredApp]),
            AppSource(id: otherFeed, name: "Other", apps: [otherApp]),
        ])
        let candidates = UpdateDiscovery.candidates(
            bundleIdentifier: "com.example.pinned", currentVersion: "1.0.0",
            catalog: catalog
        ).candidates

        let ranked = UpdateDiscovery.prioritizingPreferredSource(
            candidates,
            preferredSourceURL: URL(
                string: "https://preferred.example/feed.json?rotated=credential")!)
        XCTAssertEqual(ranked.first?.source.name, "Preferred")
        XCTAssertEqual(ranked.first?.version.versionString, "3.0.0")

        let olderPinned = UpdateDiscovery.prioritizingPreferredSource(
            candidates, preferredSourceURL: olderFeed)
        XCTAssertEqual(
            olderPinned.first?.version.versionString, "3.0.0",
            "A source preference must never promote an older release above a newer one.")
        XCTAssertNotEqual(olderPinned.first?.source.id, olderFeed)
    }

    func testUpdateBaselinePreventsDowngradeBelowLastDeviceReportedVersion() {
        var entry = LibraryEntry(
            bundleIdentifier: "com.example.app", name: "App", versionString: "2.0",
            origin: .file,
            packageURL: URL(fileURLWithPath: "/tmp/retained.ipa"),
            status: .installed, installedVersionString: "3.0")
        XCTAssertEqual(entry.updateComparisonVersion, VersionNumber("3.0"))

        entry.updateAvailableVersion = "2.5"
        XCTAssertFalse(entry.hasUpdate)
        entry.updateAvailableVersion = "not-a-version"
        XCTAssertFalse(entry.hasUpdate)
        entry.updateAvailableVersion = "3.1"
        XCTAssertTrue(entry.hasUpdate)
    }

    func testIdentityGuardRejectsUnexpectedBundleOrVersion() {
        let expected = ExpectedPackageIdentity(
            bundleIdentifier: "com.example.app", version: "3.0.0-beta.1")
        XCTAssertTrue(
            expected.matches(
                bundleIdentifier: "com.example.app", version: "3.0.0-beta.1"))
        let taggedExpected = ExpectedPackageIdentity(
            bundleIdentifier: "com.example.app", version: "v3.0.0-beta.1+build.7")
        XCTAssertTrue(
            taggedExpected.matches(
                bundleIdentifier: "com.example.app", version: "3.0.0-beta.1"))
        XCTAssertFalse(
            expected.matches(
                bundleIdentifier: "com.example.other", version: "3.0.0-beta.1"))
        XCTAssertFalse(
            expected.matches(
                bundleIdentifier: "com.example.app", version: "3.0.0"))
    }

    private func source(apps: [StoreApp]) -> AppSource {
        AppSource(
            id: URL(string: "https://updates.example/feed.json")!,
            name: "Updates Feed", apps: apps)
    }

    private func link(_ filename: String) -> AppDownloadLink {
        AppDownloadLink(url: URL(string: "https://cdn.example/\(filename).ipa")!)
    }
}
