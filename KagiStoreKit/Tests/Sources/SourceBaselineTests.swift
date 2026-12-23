//
//  SourceBaselineTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Per-source baseline semantics: a version delta is provable only
/// against a previous manifest, and records saved before the
/// provenance fields existed still load.
final class SourceBaselineTests: XCTestCase {
    private func source(_ apps: [(String, String)]) -> AppSource {
        AppSource(
            id: URL(string: "https://feeds.test/main")!,
            name: "Feed",
            apps: apps.map { bundleIdentifier, version in
                StoreApp(
                    bundleIdentifier: bundleIdentifier,
                    name: bundleIdentifier,
                    versions: [
                        AppVersion(
                            versionString: version,
                            links: [])
                    ])
            })
    }

    func testFirstCheckHasNoProvableDelta() {
        XCTAssertNil(
            SourceChangeSummary.diff(
                from: nil,
                to: source([("a", "1.0")])),
            "a first check sets the baseline; it claims no delta")
    }

    func testAddedRemovedAndUpdatedAreCounted() {
        let before = source([("a", "1.0"), ("b", "1.0"), ("c", "1.0")])
        let after = source([("a", "2.0"), ("b", "1.0"), ("d", "1.0")])
        let diff = try? XCTUnwrap(SourceChangeSummary.diff(from: before, to: after))
        XCTAssertEqual(diff?.addedApps, 1, "d appeared")
        XCTAssertEqual(diff?.removedApps, 1, "c disappeared")
        XCTAssertEqual(diff?.updatedApps, 1, "a moved to a newer version")
        XCTAssertEqual(diff?.isNoChange, false)
    }

    func testIdenticalCatalogsReportNoChange() {
        let apps = [("a", "1.0"), ("b", "2.1")]
        let diff = try? XCTUnwrap(
            SourceChangeSummary.diff(
                from: source(apps),
                to: source(apps)))
        XCTAssertEqual(diff?.addedApps, 0)
        XCTAssertEqual(diff?.removedApps, 0)
        XCTAssertEqual(diff?.updatedApps, 0)
        XCTAssertEqual(diff?.isNoChange, true)
    }

    func testOnlyTheNewestVersionCounts() {
        // An extra older build leaves the newest version untouched:
        // the delta tracks what an update would actually compare.
        let before = source([("a", "1.0")])
        let older = AppSource(
            id: URL(string: "https://feeds.test/main")!,
            name: "Feed",
            apps: [
                StoreApp(
                    bundleIdentifier: "a", name: "a",
                    versions: [
                        AppVersion(versionString: "1.0", links: []),
                        AppVersion(versionString: "0.9", links: []),
                    ])
            ])
        let diff = SourceChangeSummary.diff(from: before, to: older)
        XCTAssertEqual(diff?.updatedApps, 0)
    }

    func testRecordSavedBeforeProvenanceStillLoads() throws {
        let json = """
            {"feedURL":"https://old.test/f.json","displayName":"Old",
             "isEnabled":true,"sortOrder":3,"lastRefreshed":700000000,
             "lastError":"boom","isFavorite":true}
            """
        let record = try JSONDecoder().decode(
            SourceRecord.self,
            from: Data(json.utf8))
        XCTAssertEqual(record.displayName, "Old")
        XCTAssertEqual(record.failureStreak, 0)
        XCTAssertNil(record.lastChecked)
        XCTAssertNil(record.lastChange)
        XCTAssertTrue(record.isFavorite)
        XCTAssertEqual(record.lastError, "boom")
    }

    func testProvenanceRoundTripsThroughJSON() throws {
        var record = SourceRecord(feedURL: URL(string: "https://new.test/f")!)
        record.lastChecked = Date(timeIntervalSince1970: 1_000)
        record.failureStreak = 2
        record.lastChange = SourceChangeSummary(
            addedApps: 1,
            removedApps: 0,
            updatedApps: 3)
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(SourceRecord.self, from: data)
        XCTAssertEqual(decoded.lastChecked, record.lastChecked)
        XCTAssertEqual(decoded.failureStreak, 2)
        XCTAssertEqual(decoded.lastChange, record.lastChange)
    }
}
