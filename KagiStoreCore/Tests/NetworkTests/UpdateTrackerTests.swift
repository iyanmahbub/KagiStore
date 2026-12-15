// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import Storage
import Signing
import XCTest
@testable import KagiStoreNetwork

@MainActor
final class AppUpdateTrackerTests: XCTestCase {
    func testSemanticVersionNormalizesPrefixAndTrailingZeroComponents() {
        XCTAssertFalse(PreSignValidator.compareVersions("v1.3", isLessThan: "1.3.0"))
        XCTAssertFalse(PreSignValidator.compareVersions("1.3.0", isLessThan: "V1.3"))
    }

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
        let persistedTracker = AppUpdateTracker(defaults: defaults)
        let update = AppPackage(
            name: "Example",
            bundleIdentifier: "com.example.app",
            version: "1.2"
        )
        XCTAssertEqual(
            persistedTracker.decision(
                installedVersion: installed.version,
                available: update,
                policy: persistedTracker.policy(for: appID)
            ),
            .skipped
        )
        XCTAssertTrue(persistedTracker.summary(
            installed: [installed],
            catalog: [newer],
            sources: []
        ).actionable.isEmpty)

        tracker.setHeld(true, for: appID)
        XCTAssertEqual(
            tracker.decision(
                installedVersion: installed.version,
                available: update,
                policy: tracker.policy(for: appID)
            ),
            .held
        )

        tracker.clearPolicy(for: appID)
        let summary = tracker.summary(installed: [installed], catalog: [newer], sources: [])
        XCTAssertEqual(summary.entries.first?.decision, .updateAvailable)
    }

    func testSkipThisVersionMatchesExactVersionAndBuildButNotLaterBuilds() throws {
        let defaults = try makeDefaults()
        let tracker = AppUpdateTracker(defaults: defaults)
        let appID = UUID()
        let installed = StoredLibraryApp(
            id: appID,
            name: "Example",
            bundleIdentifier: "com.example.app",
            version: "1.2",
            buildNumber: "10",
            originKind: "signed"
        )
        let selected = AppPackage(
            name: "Example",
            bundleIdentifier: installed.bundleIdentifier,
            version: "1.2",
            buildNumber: "12"
        )
        tracker.skipVersion(selected.updateIdentity, for: appID)
        let policy = tracker.policy(for: appID)
        XCTAssertEqual(selected.updateIdentity, "1.2 (build 12)")
        XCTAssertEqual(
            tracker.decision(
                installedVersion: installed.version,
                installedBuildNumber: installed.buildNumber,
                available: selected,
                policy: policy
            ),
            .skipped
        )

        var laterBuild = selected
        laterBuild.buildNumber = "13"
        XCTAssertEqual(
            tracker.decision(
                installedVersion: installed.version,
                installedBuildNumber: installed.buildNumber,
                available: laterBuild,
                policy: policy
            ),
            .updateAvailable
        )
        XCTAssertEqual(
            tracker.decision(
                installedVersion: installed.version,
                installedBuildNumber: installed.buildNumber,
                available: laterBuild,
                policy: AppUpdateTracker.Policy(isHeld: true)
            ),
            .held
        )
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
            repository: "https://github.com/example/KagiStore",
            owner: "example",
            version: "2.0.0",
            downloadURL: "https://example.test/KagiStore.ipa",
            sha256: String(repeating: "a", count: 64),
            size: 1024,
            channel: "stable",
            manifestURL: "https://example.test/KagiStore.plist",
            bundleIdentifier: "com.example.kagistore"
        )
        let manager = SelfUpdateManager(
            installedVersion: "1.9.0",
            installedBundleIdentifier: "com.example.kagistore"
        )
        let status = try manager.status(for: feed)
        XCTAssertTrue(status.isUpdateAvailable)
        XCTAssertEqual(status.downloadURL.absoluteString, "https://example.test/KagiStore.ipa")
        XCTAssertEqual(status.sha256, String(repeating: "a", count: 64))
        XCTAssertEqual(status.manifestURL?.absoluteString, "https://example.test/KagiStore.plist")

        let manifest = try XCTUnwrap(URL(string: "https://example.test/manifest.plist"))
        let ota = try XCTUnwrap(SelfUpdateManager.otaInstallURL(manifestURL: manifest))
        XCTAssertEqual(ota.scheme, "itms-services")

        let insecureFeed = SelfUpdateManager.ReleaseFeed(
            repository: "r",
            owner: "o",
            version: "2.0",
            downloadURL: "http://example.test/app.ipa"
        )
        XCTAssertThrowsError(try SelfUpdateManager(installedVersion: "1.0").status(for: insecureFeed))
    }

    func testAppRepositoryFeedDecodesChannelVersions() async throws {
        let body = Data("""
        {
          "repositoryURL": "https://github.com/example/KagiStore",
          "owner": "example",
          "apps": [{
            "name": "KagiStore",
            "bundleIdentifier": "com.example.kagistore",
            "versions": [
              {
                "version": "1.0.0", "buildNumber": "10", "channel": "stable", "tag": "v1.0.0",
                "downloadURL": "https://example.test/stable.ipa",
                "manifestURL": "https://example.test/stable.plist",
                "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                "releaseNotes": "Stable notes"
              },
              {
                "version": "1.1.0", "buildNumber": "12", "channel": "beta", "tag": "beta-1.1.0",
                "downloadURL": "https://example.test/beta.ipa",
                "manifestURL": "https://example.test/beta.plist",
                "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                "releaseNotes": "Beta notes"
              },
              {
                "version": "1.2.0", "buildNumber": "14", "channel": "rc", "tag": "v1.2.0-rc.1",
                "downloadURL": "https://example.test/rc.ipa",
                "manifestURL": "https://example.test/rc.plist",
                "sha256": "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
                "releaseNotes": "RC notes"
              },
              {
                "version": "1.3.0", "buildNumber": "20", "channel": "nightly", "tag": "nightly",
                "downloadURL": "https://example.test/nightly.ipa",
                "manifestURL": "https://example.test/nightly.plist",
                "sha256": "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd",
                "releaseNotes": "Nightly notes"
              },
              {
                "version": "1.4.0", "buildNumber": "21", "channel": "dev", "tag": "dev",
                "downloadURL": "https://example.test/dev.ipa",
                "manifestURL": "https://example.test/dev.plist",
                "sha256": "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",
                "releaseNotes": "Dev notes"
              }
            ]
          }]
        }
        """.utf8)
        let feedURL = try XCTUnwrap(URL(string: "https://example.test/app-repo.json"))
        let manager = SelfUpdateManager(installedVersion: "1.0.0", transport: { request in
            let requestURL = request.url ?? URL(fileURLWithPath: "/")
            let response = URLResponse(
                url: requestURL,
                mimeType: "application/json",
                expectedContentLength: body.count,
                textEncodingName: "utf-8"
            )
            return (body, response)
        })

        let releases = try await manager.fetchReleases(url: feedURL)
        let betaRC = try XCTUnwrap(SelfUpdateManager.latestRelease(in: releases, channel: .betaRC))
        let nightlyDev = try XCTUnwrap(SelfUpdateManager.latestRelease(in: releases, channel: .nightlyDev))
        XCTAssertEqual(betaRC.channel, "rc")
        XCTAssertEqual(betaRC.owner, "example")
        XCTAssertEqual(betaRC.releaseNotes, "RC notes")
        XCTAssertEqual(nightlyDev.channel, "dev")
        XCTAssertEqual(nightlyDev.bundleIdentifier, "com.example.kagistore")
    }

    func testFeedTransportRejectsInsecureRedirect() async throws {
        let feedURL = try XCTUnwrap(URL(string: "https://example.test/app-repo.json"))
        let redirectedURL = try XCTUnwrap(URL(string: "http://example.test/app-repo.json"))
        let manager = SelfUpdateManager(installedVersion: "1.0.0", transport: { _ in
            let response = URLResponse(
                url: redirectedURL,
                mimeType: "application/json",
                expectedContentLength: 2,
                textEncodingName: "utf-8"
            )
            return (Data("{}".utf8), response)
        })
        do {
            _ = try await manager.fetchReleases(url: feedURL)
            XCTFail("A feed redirected to HTTP must not be accepted.")
        } catch {
            XCTAssertEqual(error as? SelfUpdateManager.UpdateError, .insecureDownloadURL)
        }
    }

    func testRevisionSuffixesAndPrereleasesCompareCorrectly() {
        XCTAssertTrue(PreSignValidator.compareVersions("1.2.0-1", isLessThan: "1.2.0-2"))
        XCTAssertTrue(PreSignValidator.compareVersions("1.2.0-rc.2", isLessThan: "1.2.0"))
        XCTAssertFalse(PreSignValidator.compareVersions("1.2.0-10", isLessThan: "1.2.0-2"))
    }

    func testPolicyDecodesEarlierPersistedShape() throws {
        let legacy = Data("{\"skippedVersion\":\"1.4\",\"isHeld\":true}".utf8)
        let policy = try JSONDecoder().decode(AppUpdateTracker.Policy.self, from: legacy)
        XCTAssertEqual(policy.skippedVersion, "1.4")
        XCTAssertTrue(policy.isHeld)
        XCTAssertFalse(policy.isIgnored)
        XCTAssertTrue(policy.pinnedSourceIDs.isEmpty)
        XCTAssertTrue(policy.includesBetaVersions)
    }

    func testPerAppBetaTrackIncludesOrExcludesPrereleases() throws {
        let defaults = try makeDefaults()
        let tracker = AppUpdateTracker(defaults: defaults)
        let appID = UUID()
        let installed = StoredLibraryApp(
            id: appID,
            name: "Example",
            bundleIdentifier: "com.example.app",
            version: "1.0"
        )
        let stable = StoredDiscoverApp(
            name: "Example", bundleIdentifier: "com.example.app", version: "1.5",
            downloadURL: URL(string: "https://example.test/stable.ipa"), sourceID: UUID()
        )
        let beta = StoredDiscoverApp(
            name: "Example", bundleIdentifier: "com.example.app", version: "2.0-beta.1",
            downloadURL: URL(string: "https://example.test/beta.ipa"), sourceID: UUID()
        )

        XCTAssertEqual(tracker.summary(installed: [installed], catalog: [stable, beta], sources: [])
            .entries.first?.available?.version, "2.0-beta.1")
        tracker.setBetaTrackEnabled(false, for: appID)
        XCTAssertEqual(tracker.summary(installed: [installed], catalog: [stable, beta], sources: [])
            .entries.first?.available?.version, "1.5")
        XCTAssertFalse(AppUpdateTracker(defaults: defaults).policy(for: appID).includesBetaVersions)
    }

    func testPinnedSourcesAndIgnoredPolicyPersist() throws {
        let defaults = try makeDefaults()
        let tracker = AppUpdateTracker(defaults: defaults)
        let appID = UUID()
        let preferredSource = UUID()
        let otherSource = UUID()
        let installed = StoredLibraryApp(
            id: appID,
            name: "Example",
            bundleIdentifier: "com.example.app",
            version: "1.0"
        )
        let preferred = StoredDiscoverApp(
            name: "Example", bundleIdentifier: "com.example.app", version: "1.2",
            downloadURL: URL(string: "https://example.test/preferred.ipa"), sourceID: preferredSource
        )
        let newerElsewhere = StoredDiscoverApp(
            name: "Example", bundleIdentifier: "com.example.app", version: "1.8",
            downloadURL: URL(string: "https://example.test/other.ipa"), sourceID: otherSource
        )
        let sources = [
            StoredRepoSource(
                id: preferredSource, name: "Preferred", url: URL(fileURLWithPath: "/one")
            ),
            StoredRepoSource(id: otherSource, name: "Other", url: URL(fileURLWithPath: "/two"))
        ]

        tracker.setPinnedSources([preferredSource], for: appID)
        tracker.setIgnored(true, for: appID)
        let summary = tracker.summary(
            installed: [installed], catalog: [preferred, newerElsewhere], sources: sources
        )
        XCTAssertEqual(summary.entries.first?.available?.version, "1.2")
        XCTAssertEqual(summary.entries.first?.decision, .ignored)
        XCTAssertEqual(
            AppUpdateTracker(defaults: defaults).policy(for: appID).pinnedSourceIDs,
            Set([preferredSource])
        )
    }

    func testRollbackStorePersistsArchiveMetadataAndCopiesFile() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rollback-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("installed.ipa")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("archive".utf8).write(to: source)
        let store = UpdateRollbackStore(directoryURL: directory.appendingPathComponent("backups"))

        let record = try await store.createBackup(
            appID: UUID(), appName: "Example", version: "1.0", archiveURL: source
        )
        let records = await store.records()
        XCTAssertEqual(records, [record])
        XCTAssertEqual(try Data(contentsOf: record.backupArchiveURL), Data("archive".utf8))
    }

    func testSelfUpdateRejectsMalformedSHA256Metadata() throws {
        let feed = SelfUpdateManager.ReleaseFeed(
            repository: "repository",
            owner: "owner",
            version: "2.0",
            downloadURL: "https://example.test/app.ipa",
            sha256: "xyz"
        )
        XCTAssertThrowsError(try SelfUpdateManager(installedVersion: "1.0").status(for: feed)) { error in
            XCTAssertEqual(error as? SelfUpdateManager.UpdateError, .invalidChecksum)
        }
    }

    func testPackageMustMatchPublishedSHA256BeforeInstallation() async throws {
        let payload = Data("verified package bytes".utf8)
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-update-\(UUID().uuidString).ipa")
        let downloadURL = try XCTUnwrap(URL(string: "https://example.test/KagiStore.ipa"))
        let feed = SelfUpdateManager.ReleaseFeed(
            repository: "https://github.com/example/KagiStore",
            owner: "example",
            version: "2.0.0",
            downloadURL: downloadURL.absoluteString,
            sha256: digest,
            size: Int64(payload.count),
            channel: "stable",
            manifestURL: "https://example.test/KagiStore.plist"
        )
        let manager = SelfUpdateManager(installedVersion: "1.0.0", downloadTransport: { request in
            try payload.write(to: temporaryURL)
            let responseURL = request.url ?? downloadURL
            let response = URLResponse(
                url: responseURL,
                mimeType: "application/octet-stream",
                expectedContentLength: payload.count,
                textEncodingName: nil
            )
            return (temporaryURL, response)
        })
        let verifiedDigest = try await manager.verifyDownload(for: feed)
        XCTAssertEqual(verifiedDigest, digest)

        var mismatchedFeed = feed
        mismatchedFeed.sha256 = String(repeating: "0", count: 64)
        do {
            _ = try await manager.verifyDownload(for: mismatchedFeed)
            XCTFail("A package with a different checksum must not be installed.")
        } catch let error as SelfUpdateManager.UpdateError {
            XCTAssertEqual(error, .checksumMismatch(expected: String(repeating: "0", count: 64), actual: digest))
        }
    }
}
