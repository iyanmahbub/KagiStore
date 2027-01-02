//
//  SourceReadinessTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class SourceReadinessTests: XCTestCase {
    private let feed = URL(string: "https://source.example/feed.json")!

    private func link(_ checksum: String?) -> AppDownloadLink {
        AppDownloadLink(
            url: URL(string: "https://source.example/app.ipa")!, size: 1024, checksum: checksum)
    }

    private func source(_ versions: [[AppDownloadLink]]) -> AppSource {
        let apps = versions.enumerated().map { index, links in
            StoreApp(
                bundleIdentifier: "com.example.app\(index)", name: "App \(index)",
                versions: [AppVersion(versionString: "1.0", links: links)])
        }
        return AppSource(id: feed, name: "Example", apps: apps)
    }

    private let digest = String(repeating: "a", count: 64)

    func testASourceThatShipsNoDigestsIsUnverifiable() {
        let readiness = SourceReadiness.evaluate(source([[link(nil)], [link(nil)]]))
        XCTAssertEqual(readiness.verdict, .unverifiable)
        XCTAssertEqual(readiness.packageCount, 2)
        XCTAssertEqual(readiness.digestCount, 0)
        XCTAssertFalse(readiness.canVerifyEveryPackage)
        XCTAssertNotNil(readiness.warning)
    }

    func testAFeedWithOneDigestIsPartialNotVerified() {
        let readiness = SourceReadiness.evaluate(source([[link(digest)], [link(nil)]]))
        XCTAssertEqual(readiness.verdict, .partial)
        XCTAssertEqual(readiness.unverifiedCount, 1)
        XCTAssertEqual(readiness.summary, "1 of 2 packages publish a SHA-256")
        XCTAssertTrue(readiness.warning?.contains("will not be downloaded") == true)
    }

    func testEveryDigestPresentIsVerifiable() {
        let readiness = SourceReadiness.evaluate(source([[link(digest)], [link(digest)]]))
        XCTAssertEqual(readiness.verdict, .verifiable)
        XCTAssertTrue(readiness.canVerifyEveryPackage)
        XCTAssertNil(readiness.warning)
    }

    func testASourceWithoutPackagesIsEmptyRatherThanVerified() {
        let readiness = SourceReadiness.evaluate(AppSource(id: feed, name: "Empty"))
        XCTAssertEqual(readiness.verdict, .empty)
        XCTAssertFalse(readiness.canVerifyEveryPackage)
        XCTAssertNil(readiness.warning)
    }

    func testAMalformedDigestDoesNotCount() {
        let short = String(repeating: "a", count: 40)
        let readiness = SourceReadiness.evaluate(source([[link(short)]]))
        XCTAssertEqual(readiness.digestCount, 0)
        XCTAssertEqual(readiness.verdict, .unverifiable)
    }

    func testDigestsAreCountedPerLinkNotPerApp() {
        let twoLinks = [link(digest), link(nil)]
        let readiness = SourceReadiness.evaluate(source([twoLinks]))
        XCTAssertEqual(readiness.appCount, 1)
        XCTAssertEqual(readiness.packageCount, 2)
        XCTAssertEqual(readiness.digestCount, 1)
    }

    func testTheBadgeNamesTheMissingEvidenceAndStaysSilentWhenThereIsADigest() {
        let verified = SourceCatalog(sources: [source([[link(digest)]])])
            .entry(bundleIdentifier: "com.example.app0")
        XCTAssertNil(verified?.verificationBadge)
        let unverified = SourceCatalog(sources: [source([[link(nil)]])])
            .entry(bundleIdentifier: "com.example.app0")
        XCTAssertEqual(unverified?.verificationBadge, "No SHA-256")
    }

    func testTheCatalogEntryAnswersAboutItsNewestVersion() {
        let catalog = SourceCatalog(sources: [
            source([[link(nil)], [link(digest)]]),
            AppSource(
                id: URL(string: "https://other.example/feed.json")!, name: "Other",
                apps: [
                    StoreApp(
                        bundleIdentifier: "com.example.app0", name: "App 0",
                        versions: [AppVersion(versionString: "2.0", links: [link(digest)])])
                ]),
        ])
        let entry = catalog.entry(bundleIdentifier: "com.example.app0")
        XCTAssertNotNil(entry)
        XCTAssertTrue(entry?.newestVersionPublishesDigest == true)
        let unverified = SourceCatalog(sources: [source([[link(nil)]])])
            .entry(bundleIdentifier: "com.example.app0")
        XCTAssertFalse(unverified?.newestVersionPublishesDigest == true)
    }
}
