// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Storage
import XCTest
@testable import Network

@MainActor
final class AppUpdateTrackerTests: XCTestCase {
    private func makeDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "update-tracker.\(UUID().uuidString)"))
    }

    func testTrackerFlagsNewerFeedVersion() throws {
        let defaults = try makeDefaults()
        let tracker = AppUpdateTracker(defaults: defaults)
        let appID = UUID()
        let installed = StoredLibraryApp(
            id: appID,
            name: "Example",
            bundleIdentifier: "com.example.app",
            version: "1.0",
            originKind: "signed"
        )
        let newer = StoredDiscoverApp(
            name: "Example",
            bundleIdentifier: "com.example.app",
            version: "1.2",
            downloadURL: URL(string: "https://example.test/app.ipa"),
            sourceID: UUID()
        )
        let summary = tracker.summary(installed: [installed], catalog: [newer], sources: [])
        XCTAssertEqual(summary.badgeCount, 1)
        XCTAssertEqual(summary.entries.first?.decision, .updateAvailable)
    }

    @MainActor
    func testSkippedVersionAndHoldSuppressUpdates() throws {
        let defaults = try makeDefaults()
        let tracker = AppUpdateTracker(defaults: defaults)
        let appID = UUID()
        let installed = StoredLibraryApp(
            id: appID,
            name: "Example",
            bundleIdentifier: "com.example.app",
            version: "1.0",
            originKind: "signed"
        )
        let newer = StoredDiscoverApp(
            name: "Example",
            bundleIdentifier: "com.example.app",
            version: "1.2",
            downloadURL: URL(string: "https://example.test/app.ipa"),
            sourceID: UUID()
        )

        tracker.skipVersion("1.2", for: appID)
        XCTAssertEqual(tracker.decision(installedVersion: installed.version, available: AppPackage(name: "Example", bundleIdentifier: "com.example.app", version: "1.2"), policy: tracker.policy(for: appID)), .skipped)

        tracker.setHeld(true, for: appID)
        XCTAssertEqual(tracker.decision(installedVersion: installed.version, available: AppPackage(name: "Example", bundleIdentifier: "com.example.app", version: "1.2"), policy: tracker.policy(for: appID)), .held)

        tracker.clearPolicy(for: appID)
        let summary = tracker.summary(installed: [installed], catalog: [newer], sources: [])
        XCTAssertEqual(summary.entries.first?.decision, .updateAvailable)
    }

    func testCloneSuffixesCompareAgainstTheBaseBundleIdentifier() {
        let installed = StoredLibraryApp(
            name: "Example Work",
            bundleIdentifier: "com.example.app.clone.work",
            version: "1.0",
            originKind: "signed"
        )
        XCTAssertEqual(AppUpdateTracker.baseBundleIdentifier(for: installed), "com.example.app")
    }

    func testSelfUpdateManagerComparesVersionsAndBuildsOTAURL() throws {
        let feed = SelfUpdateManager.ReleaseFeed(
            repository: "KagiStore",
            owner: "example",
            version: "2.0.0",
            downloadURL: "https://example.test/KagiStore.ipa"
        )
        let manager = SelfUpdateManager(installedVersion: "1.9.0")
        let status = try manager.status(for: feed)
        XCTAssertTrue(status.isUpdateAvailable)
        XCTAssertEqual(status.downloadURL.absoluteString, "https://example.test/KagiStore.ipa")

        let manifest = try XCTUnwrap(URL(string: "https://example.test/manifest.plist"))
        let ota = try XCTUnwrap(SelfUpdateManager.otaInstallURL(manifestURL: manifest))
        XCTAssertEqual(ota.scheme, "itms-services")

        XCTAssertThrowsError(try SelfUpdateManager(installedVersion: "1.0").status(
            for: SelfUpdateManager.ReleaseFeed(repository: "r", owner: "o", version: "2.0", downloadURL: "http://example.test/app.ipa")
        ))
    }
}
