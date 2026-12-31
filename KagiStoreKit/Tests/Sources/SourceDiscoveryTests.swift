//
//  SourceDiscoveryTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class SourceDiscoveryTests: XCTestCase {
    func testFeedIdentityNormalizesHostDefaultPortAndFragment() throws {
        let first = URL(string: "https://Feeds.Example:443/apps.json#section")!
        let second = URL(string: "https://feeds.example/apps.json")!
        XCTAssertEqual(
            try SourceURLIdentity.identity(for: first),
            try SourceURLIdentity.identity(for: second))
        XCTAssertEqual(
            try SourceURLIdentity.canonicalFeedURL(first).absoluteString,
            "https://feeds.example/apps.json")
    }

    func testGitHubRepositoryAndReleasesEndpointShareIdentity() throws {
        let repo = URL(string: "https://github.com/Example/FeedRepo")!
        let releases = URL(string: "https://api.github.com/repos/example/feedrepo/releases")!
        XCTAssertEqual(
            try SourceURLIdentity.identity(for: repo),
            try SourceURLIdentity.identity(for: releases))
        XCTAssertEqual(
            try SourceURLIdentity.identity(for: repo),
            "github:example/feedrepo")
    }

    func testRejectsAmbiguousGitHubPathsAndQueries() {
        for raw in [
            "https://github.com/publisher/feed/tree/main",
            "https://api.github.com/repos/publisher/feed/issues",
            "https://github.com/publisher/feed?token=not-a-feed",
        ] {
            XCTAssertThrowsError(try SourceURLIdentity.identity(for: URL(string: raw)!))
        }
    }

    func testRejectsCredentialsLocalHostsLiteralAddressesAndAuthQueries() {
        let rejected = [
            "https://user:pass@feeds.example/feed.json",
            "https://localhost/feed.json",
            "https://printer.local/feed.json",
            "https://127.0.0.1/feed.json",
            "https://[::1]/feed.json",
            "https://feeds.example/feed.json?access_token=secret",
        ]
        for raw in rejected {
            let url = URL(string: raw)!
            XCTAssertThrowsError(try SourceURLIdentity.normalizedURL(url), raw)
        }
    }

    func testHTTPIsOnlyAcceptedWhenExplicitlyAllowed() throws {
        let http = URL(string: "http://feeds.example/feed.json")!
        XCTAssertThrowsError(try SourceURLIdentity.normalizedURL(http))
        XCTAssertEqual(
            try SourceURLIdentity.normalizedURL(http, requireHTTPS: false), http)
    }

    func testGitHubRepositoryAcceptsOnlyCanonicalGitHubLinks() throws {
        XCTAssertEqual(try GitHubRepository("Publisher/Feed").slug, "Publisher/Feed")
        XCTAssertEqual(
            try GitHubRepository("https://github.com/Publisher/Feed").slug,
            "Publisher/Feed")
        XCTAssertEqual(
            try GitHubRepository("https://api.github.com/repos/Publisher/Feed/releases").slug,
            "Publisher/Feed")
        XCTAssertEqual(
            try GitHubRepository("https://github.com/Publisher/Feed/releases").slug,
            "Publisher/Feed")
    }

    func testGitHubRepositoryRejectsForeignHostsAndDecoratedURLs() {
        let rejected = [
            "https://evil.example/Publisher/Feed",
            "http://github.com/Publisher/Feed",
            "https://user@github.com/Publisher/Feed",
            "https://github.com:8443/Publisher/Feed",
            "https://github.com/Publisher/Feed?token=secret",
            "https://github.com/Publisher/Feed#releases",
            "https://github.com/Publisher/Feed/tree/main",
            "https://api.github.com/repos/Publisher/Feed/issues",
        ]
        for value in rejected {
            XCTAssertThrowsError(try GitHubRepository(value), value)
        }
    }

    func testCandidateBoundsAndCleansUntrustedSearchMetadata() throws {
        let repo = try GitHubRepository("Publisher/Feed")
        let candidate = SourceDiscoveryCandidate(
            repository: repo,
            summary: "A feed\u{0000} description",
            topics: [String](repeating: String(repeating: "x", count: 100), count: 40),
            stars: -5,
            isArchived: true)
        XCTAssertEqual(candidate.summary, "A feed description")
        XCTAssertEqual(candidate.topics.count, 30)
        XCTAssertEqual(candidate.topics.first?.count, 80)
        XCTAssertEqual(candidate.stars, 0)
        XCTAssertTrue(candidate.isArchived)
        XCTAssertTrue(candidate.matches("publisher/feed"))
    }

    func testReleaseResolverPreservesPrereleaseChannelAndStableBuilds() throws {
        let payload = """
            [
              {"tag_name":"v2.0","prerelease":false,"assets":[{"name":"stable.ipa","browser_download_url":"https://cdn.example/stable.ipa"}]},
              {"tag_name":"v2.1-beta","prerelease":true,"assets":[{"name":"beta.tipa","browser_download_url":"https://cdn.example/beta.tipa"}]}
            ]
            """
        let stable = try ReleaseFeedResolver.versions(fromReleases: Data(payload.utf8))
        let all = try ReleaseFeedResolver.versions(fromReleases: Data(payload.utf8), track: .all)
        XCTAssertEqual(stable.map(\.versionString), ["2.0"])
        XCTAssertNil(stable.first?.channel)
        XCTAssertEqual(all.first(where: { $0.versionString == "2.1-beta" })?.channel, "prerelease")
        XCTAssertEqual(all.first(where: { $0.versionString == "2.0" })?.channel, nil)
    }
}
