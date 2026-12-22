//
//  SearchAndLibraryQueryTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class SearchAndLibraryQueryTests: XCTestCase {
    func testSearchActorSortsAndDeduplicatesAcrossStores() async {
        let feedURL = URL(string: "https://search.test/feed.json")!
        let catalog = SourceCatalog(sources: [
            AppSource(
                id: feedURL,
                name: "Search feed",
                apps: [
                    StoreApp(
                        bundleIdentifier: "test.alpha",
                        name: "Alpha App",
                        category: .utilities,
                        versions: []),
                    StoreApp(
                        bundleIdentifier: "test.beta",
                        name: "Beta App",
                        category: .games,
                        versions: []),
                ])
        ])
        let library = [
            LibraryEntry(
                bundleIdentifier: "test.alpha",
                name: "Alpha App",
                versionString: "1.0",
                origin: .file)
        ]
        let sources = [SourceRecord(feedURL: feedURL, displayName: "Alpha Source")]

        let results = await SearchQueryService.shared.results(
            term: "alpha",
            scope: .all,
            sortOrder: .name,
            installedOnly: false,
            catalog: catalog,
            library: library,
            sources: sources,
            certificateNames: ["Alpha Cert"],
            catalogRevision: 1,
            recordsRevision: 1,
            libraryRevision: 1,
            identityRevision: 1)

        XCTAssertEqual(results, ["Alpha App", "Alpha Cert", "Alpha Source"])
    }

    func testLibrarySortActorReturnsStableNameOrderAndReusesRevision() async {
        let entries = [
            LibraryEntry(
                bundleIdentifier: "test.zulu",
                name: "Zulu",
                versionString: "1.0",
                origin: .file),
            LibraryEntry(
                bundleIdentifier: "test.alpha",
                name: "Alpha",
                versionString: "1.0",
                origin: .file),
        ]

        let first = await LibraryListQueryService.shared.sortedEntries(
            entries,
            revision: 25,
            sort: .name)
        let cached = await LibraryListQueryService.shared.sortedEntries(
            Array(entries.reversed()),
            revision: 25,
            sort: .name)

        XCTAssertEqual(first.map(\.name), ["Alpha", "Zulu"])
        XCTAssertEqual(cached.map(\.name), ["Alpha", "Zulu"])
    }
}
