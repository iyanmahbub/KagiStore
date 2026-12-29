//
//  RepositoryBatch2Tests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// Bulk lists keep order, state and 500 entries — and report what they skipped.
final class BulkSourceListCodecTests: XCTestCase {
    private func document(_ urls: [String]) -> SourceListDocument {
        SourceListDocument(entries: urls.compactMap { SourceListEntry(url: $0) })
    }

    func testOrderAndEnabledStateSurviveARoundTrip() throws {
        var list = document(["https://a.example/repo.json", "https://b.example/repo.json"])
        list.setEnabled(false, forURL: "https://b.example/repo.json")
        let text = BulkSourceListCodec.exportList(list, format: .text)
        XCTAssertTrue(text.contains("# https://b.example/repo.json"), text)
        let report = try BulkSourceListCodec.importList(text, format: .text)
        XCTAssertEqual(report.document.entries.map(\.url), list.entries.map(\.url))
        XCTAssertEqual(report.document.entries.map(\.isEnabled), [true, false])
    }

    func testJsonCarriesNamesAndState() throws {
        var list = document(["https://a.example/r.json"])
        list.entries[0].name = "Alpha"
        list.setEnabled(false, forURL: "https://a.example/r.json")
        let json = BulkSourceListCodec.exportList(list, format: .json)
        let report = try BulkSourceListCodec.importList(json)
        XCTAssertEqual(report.format, .json)
        XCTAssertEqual(report.document.entries.first?.name, "Alpha")
        XCTAssertEqual(report.document.entries.first?.isEnabled, false)
    }

    func testBadLinesAreSkippedWithTheirNumbers() throws {
        let text = """
            https://a.example/r.json
            not a url
            # a comment
            https://a.example/r.json
            """
        let report = try BulkSourceListCodec.importList(text, format: .text)
        XCTAssertEqual(report.document.entries.count, 1)
        XCTAssertEqual(report.skipped.map(\.position), [2, 3, 4])
        XCTAssertEqual(report.skipped.map(\.reason), [.notAnHTTPURL, .comment, .duplicate])
        XCTAssertTrue(report.summary.contains("3 lines skipped"), report.summary)
    }

    func testDuplicateHostsDifferingInCaseAreOneSource() {
        let list = document([
            "https://A.Example/repo.json", "https://a.example/repo.json",
            "https://a.example/other.json",
        ])
        XCTAssertEqual(list.entries.count, 2)
    }

    func testEverythingPastFiveHundredIsRefusedRatherThanDroppedQuietly() {
        let lines = (0..<502).map { "https://s\($0).example/r.json" }.joined(separator: "\n")
        let report = BulkSourceListCodec.importText(lines)
        XCTAssertEqual(report.document.entries.count, 500)
        XCTAssertEqual(report.skipped.filter { $0.reason == .beyondLimit }.count, 2)
    }

    func testMovingASourceKeepsEveryOtherOne() {
        var list = document([
            "https://a.example/r.json", "https://b.example/r.json", "https://c.example/r.json",
        ])
        list.move(from: 2, to: 0)
        XCTAssertEqual(
            list.entries.map(\.url),
            [
                "https://c.example/r.json", "https://a.example/r.json",
                "https://b.example/r.json",
            ])
        list.move(from: 9, to: 1)
        XCTAssertEqual(list.entries.count, 3)
    }

    func testMalformedJsonIsAStructuralFailure() {
        XCTAssertThrowsError(try BulkSourceListCodec.importList("{ nope")) { error in
            guard let failure = error as? BulkSourceListCodec.Failure,
                case .malformedJSON = failure
            else {
                return XCTFail("expected malformedJSON, got \(error)")
            }
        }
        XCTAssertThrowsError(try BulkSourceListCodec.importList("")) { error in
            XCTAssertEqual(error as? BulkSourceListCodec.Failure, .empty)
        }
    }

    func testOnlyHTTPURLsAreSources() {
        XCTAssertNil(SourceListEntry(url: "ftp://a.example/r.json"))
        XCTAssertNil(SourceListEntry(url: "file:///etc/passwd"))
        XCTAssertNil(SourceListEntry(url: "https://"))
        XCTAssertNotNil(SourceListEntry(url: "http://192.168.1.4:8080/repo.json"))
    }
}

/// The same app from four feeds, one row, and the best offer first.
final class RepositoryAggregatorTests: XCTestCase {
    private let feedA = URL(string: "https://a.example/repo.json")!
    private let feedB = URL(string: "https://b.example/repo.json")!

    private func app(
        _ identifier: String = "com.example.app", version: String, source: URL,
        name: String = "App", hash: String? = String(repeating: "a", count: 64),
        permissions: [String] = []
    ) -> RepositoryApp {
        RepositoryApp(
            bundleIdentifier: identifier, name: name, version: version,
            downloadURL: URL(string: "https://dl.example/\(version).ipa")!,
            declaredSHA256: hash,
            permissionKeys: permissions, sourceURL: source, sourceName: source.host ?? "",
            sourceDialect: .altStore)
    }

    func testVersionComparisonIsNumericNotLexical() {
        XCTAssertEqual(
            DuplicateAppMerger.compareVersions("1.10", "1.9"), .orderedDescending)
        XCTAssertEqual(DuplicateAppMerger.compareVersions("2.0", "2.0.0"), .orderedSame)
        XCTAssertEqual(
            DuplicateAppMerger.compareVersions("1.0-beta", "1.0"), .orderedSame)
        XCTAssertEqual(
            DuplicateAppMerger.compareVersions("1.0.1", "1.1"), .orderedAscending)
    }

    func testOneRowPerBundleIdentifierWithTheNewestFirst() {
        let merged = DuplicateAppMerger.merge([
            app(version: "1.2", source: feedA),
            app(version: "1.10", source: feedB),
        ])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].offers.map(\.version), ["1.10", "1.2"])
        XCTAssertEqual(merged[0].availabilityText, "Available from 2 sources")
        XCTAssertEqual(merged[0].preferred?.version, "1.10")
    }

    func testADeclaredHashBreaksATieBeforeTheSourceName() {
        let merged = DuplicateAppMerger.merge([
            app(version: "2.0", source: feedA, hash: nil),
            app(version: "2.0", source: feedB),
        ])
        XCTAssertEqual(merged[0].preferred?.sourceURL, feedB)
        XCTAssertTrue(merged[0].preferred?.hasDeclaredHash ?? false)
    }

    func testTheSourcePickerCanChooseAnExplicitSource() {
        let merged = DuplicateAppMerger.merge([
            app(version: "1.10", source: feedB), app(version: "1.2", source: feedA),
        ])[0]
        XCTAssertEqual(merged.offer(from: feedA)?.version, "1.2")
        XCTAssertNil(merged.offer(from: URL(string: "https://c.example")!))
    }

    func testPermissionsAreTheUnionOfTheOffers() {
        let merged = DuplicateAppMerger.merge([
            app(version: "1.0", source: feedA, permissions: ["NSCameraUsageDescription"]),
            app(version: "1.1", source: feedB, permissions: ["NSMicrophoneUsageDescription"]),
        ])[0]
        XCTAssertEqual(
            merged.permissionKeys,
            ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"])
    }

    func testOnlyA64DigitHexIsAHash() {
        XCTAssertNotNil(VerifiedArchiveHash(String(repeating: "F", count: 64)))
        XCTAssertNil(VerifiedArchiveHash(String(repeating: "f", count: 63)))
        XCTAssertNil(VerifiedArchiveHash("zz" + String(repeating: "a", count: 62)))
    }

    func testAVerifiedHashMustMatchTheBytes() throws {
        let data = Data("payload".utf8)
        let digest = VerifiedArchiveHash.digest(of: data)
        XCTAssertEqual(try VerifiedArchiveHash.verify(data, declared: digest).sha256, digest)
        XCTAssertThrowsError(try VerifiedArchiveHash.verify(data, declared: nil)) { error in
            XCTAssertEqual(error as? VerifiedArchiveHash.Failure, .notDeclared)
        }
        XCTAssertThrowsError(
            try VerifiedArchiveHash.verify(data, declared: String(repeating: "b", count: 64))
        ) { error in
            guard let failure = error as? VerifiedArchiveHash.Failure,
                case .mismatch = failure
            else {
                return XCTFail("expected a mismatch, got \(error)")
            }
        }
    }

    func testTheNormalizerReadsAltStoreAndPlainJSON() throws {
        let altStore = """
            {"apps":[{"bundleIdentifier":"com.example.app","name":"App","versions":[
              {"version":"1.2","downloadURL":"https://dl.example/1.2.ipa",
               "sha256":"\(String(repeating: "a", count: 64))"}]}]}
            """
        let normalizer = RepositoryFeedNormalizer()
        let alt = try normalizer.apps(
            in: Data(altStore.utf8), feedURL: feedA, sourceName: "A")
        XCTAssertEqual(alt.dialect, .altStore)
        XCTAssertEqual(alt.apps.first?.version, "1.2")
        XCTAssertEqual(alt.apps.first?.declaredSHA256, String(repeating: "a", count: 64))

        let plain = """
            [{"bundleID":"com.example.two","title":"Two","downloadURL":
              "https://dl.example/two.ipa","version":"3.1"}]
            """
        let flat = try normalizer.apps(in: Data(plain.utf8), feedURL: feedB, sourceName: "B")
        XCTAssertEqual(flat.apps.first?.bundleIdentifier, "com.example.two")
        XCTAssertEqual(flat.apps.first?.name, "Two")
    }

    func testAFeedWithNoReadableAppIsRefused() {
        XCTAssertThrowsError(
            try RepositoryFeedNormalizer().apps(
                in: Data(#"{"apps":[]}"#.utf8), feedURL: feedA, sourceName: "A")
        ) { error in
            XCTAssertEqual(error as? RepositoryFeedNormalizer.Failure, .noApps)
        }
    }
}
