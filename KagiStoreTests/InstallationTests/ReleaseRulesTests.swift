//
//  ReleaseRulesTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Release-feed and repository rules: repository references normalize to
/// a clean `owner/name` slug (credentials stripped, foreign hosts
/// refused at the source URL), release lists filter by track and pick
/// only package assets, and package edits preserve the incoming version
/// and build unless they are explicitly replaced.
///
/// Re-expresses the release-rules scenarios — repository parsing,
/// asset selection, newer/older filtering, settings that cannot
/// disappear, and version preservation — against KagiStore's
/// `GitHubRepository`, `ReleaseFeedResolver`, and `PackageEditor`.
final class ReleaseRulesTests: XCTestCase {
    // MARK: - Repository parsing

    func testRepositoryReferencesNormalizeToASlug() throws {
        XCTAssertEqual(try GitHubRepository("owner/app.git").slug, "owner/app")
        XCTAssertEqual(
            try GitHubRepository("https://github.com/owner/app/releases/tag/v2").slug,
            "owner/app")
        XCTAssertEqual(
            try GitHubRepository("https://api.github.com/repos/owner/app/releases").slug,
            "owner/app")
        XCTAssertEqual(try GitHubRepository("  owner/app  ").slug, "owner/app")
    }

    func testMalformedRepositoryReferencesThrow() {
        for bad in ["a", "own er/app", "owner/..", "owner/../..", ""] {
            XCTAssertThrowsError(try GitHubRepository(bad), "must refuse: \(bad)")
        }
    }

    func testSourceURLGuardRefusesForeignHosts() {
        XCTAssertNil(
            GitHubRepository.parse(
                sourceURL: URL(string: "https://evil.example/owner/app")!))
        XCTAssertNil(
            GitHubRepository.parse(
                sourceURL: URL(string: "https://github.com.evil.example/owner/app")!))
        XCTAssertNotNil(
            GitHubRepository.parse(
                sourceURL: URL(string: "https://github.com/owner/app")!))
    }

    func testCredentialsInASourceURLNeverReachTheAPIAddress() throws {
        let repo = try XCTUnwrap(
            GitHubRepository.parse(
                sourceURL: URL(string: "https://secret@github.com/owner/app")!))
        XCTAssertEqual(repo.slug, "owner/app")
        XCTAssertFalse(
            repo.releasesAPIURL.absoluteString.contains("secret"),
            "the rebuilt API URL must not carry userinfo")
        XCTAssertEqual(repo.placeholderBundleIdentifier, "github.owner.app")
    }

    // MARK: - Release feed rules

    private func feedJSON() -> Data {
        let json = """
            [
              {"tag_name": "v3.0", "prerelease": true,
               "published_at": "2026-11-01T00:00:00Z",
               "assets": [{"name": "App.ipa", "size": 30,
                           "url": "https://api.github.com/repos/o/r/releases/assets/3"}]},
              {"tag_name": "v2.0", "prerelease": false,
               "published_at": "2026-06-01T00:00:00Z",
               "assets": [
                 {"name": "App.ipa", "size": 20,
                  "url": "https://api.github.com/repos/o/r/releases/assets/2"},
                 {"name": "notes.txt", "size": 9,
                  "url": "https://api.github.com/repos/o/r/releases/assets/9"}]},
              {"tag_name": "v1.0", "prerelease": false,
               "assets": [{"name": "notes.txt", "size": 1,
                           "url": "https://api.github.com/repos/o/r/releases/assets/1"}]}
            ]
            """
        return Data(json.utf8)
    }

    func testStableTrackKeepsOnlyStableReleasesWithPackages() throws {
        let versions = try ReleaseFeedResolver.versions(
            fromReleases: feedJSON(), track: .stable)
        XCTAssertEqual(
            versions.map(\.versionString), ["2.0"],
            "prereleases and package-less releases are dropped")
        let version = try XCTUnwrap(versions.first)
        XCTAssertEqual(version.links.count, 1, "only package assets survive")
        XCTAssertEqual(
            version.links.first?.url.absoluteString,
            "https://api.github.com/repos/o/r/releases/assets/2")
        XCTAssertEqual(version.links.first?.size, 20)
        XCTAssertNotNil(version.date, "published_at is parsed")
    }

    func testPrereleaseAndAllTracks() throws {
        let prereleases = try ReleaseFeedResolver.versions(
            fromReleases: feedJSON(), track: .prerelease)
        XCTAssertEqual(prereleases.map(\.versionString), ["3.0"])

        let everything = try ReleaseFeedResolver.versions(
            fromReleases: feedJSON(), track: .all)
        XCTAssertEqual(
            everything.map(\.versionString), ["3.0", "2.0"],
            "feed order is preserved, newest first")
    }

    func testCustomPackageFilterReplacesTheDefault() throws {
        let notesOnly = try ReleaseFeedResolver.versions(
            fromReleases: feedJSON(), track: .all,
            packageFilter: { assets in
                assets.filter { $0.name.hasSuffix(".txt") }
            })
        XCTAssertEqual(
            notesOnly.map(\.versionString), ["2.0", "1.0"],
            "a release with no matching asset is passed over")
    }

    func testGarbageFeedIsTypedFailure() {
        XCTAssertThrowsError(
            try ReleaseFeedResolver.versions(
                fromReleases: Data("not json".utf8), track: .stable)
        ) { error in
            guard case StoreError.decodingFailed = error else {
                return XCTFail("decodingFailed expected, got \(error)")
            }
        }
    }

    func testVersionTagsLoseExactlyOneLeadingV() {
        XCTAssertEqual(ReleaseFeedResolver.normalize(tag: "v2.4"), "2.4")
        XCTAssertEqual(ReleaseFeedResolver.normalize(tag: "2.4"), "2.4")
        XCTAssertEqual(ReleaseFeedResolver.normalize(tag: "version"), "version")
        XCTAssertEqual(ReleaseFeedResolver.normalize(tag: "v"), "v")
    }

    // MARK: - Version and build preservation

    private func makeBundle() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReleaseRules-\(UUID().uuidString)")
            .appendingPathComponent("Demo.app")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.demo",
            "CFBundleName": "Demo",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "42",
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: dir.appendingPathComponent("Info.plist"))
        return dir
    }

    private func readBundle(_ dir: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: dir.appendingPathComponent("Info.plist"))
        return try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any])
    }

    func testEditsPreserveIncomingVersionAndBuild() throws {
        let dir = try makeBundle()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        try PackageEditor().apply(
            PackageEditOptions(displayName: "Renamed"), to: dir)
        let plist = try readBundle(dir)
        XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "1.0")
        XCTAssertEqual(plist["CFBundleVersion"] as? String, "42")
        XCTAssertEqual(plist["CFBundleDisplayName"] as? String, "Renamed")
    }

    func testExplicitVersionAndBuildReplaceTheIncomingOnes() throws {
        let dir = try makeBundle()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        try PackageEditor().apply(
            PackageEditOptions(version: "2.4", buildVersion: "2409"), to: dir)
        let plist = try readBundle(dir)
        XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "2.4")
        XCTAssertEqual(plist["CFBundleVersion"] as? String, "2409")
    }

    func testEmptyReplacementValuesDoNotEraseExistingOnes() throws {
        let dir = try makeBundle()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        try PackageEditor().apply(
            PackageEditOptions(version: "", buildVersion: ""), to: dir)
        let plist = try readBundle(dir)
        XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "1.0")
        XCTAssertEqual(plist["CFBundleVersion"] as? String, "42")
    }
}
