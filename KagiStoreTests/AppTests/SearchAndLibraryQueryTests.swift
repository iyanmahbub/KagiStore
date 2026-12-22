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

    func testLibraryFiltersRunInTheQueryService() async {
        let imported = LibraryEntry(
            bundleIdentifier: "test.imported",
            name: "Imported",
            versionString: "1.0",
            origin: .file)
        let installed = LibraryEntry(
            bundleIdentifier: "test.installed",
            name: "Installed",
            versionString: "1.0",
            origin: .link,
            packageURL: URL(fileURLWithPath: "/tmp/installed.ipa"),
            status: .installed,
            signedWith: "Test Identity")
        var update = LibraryEntry(
            bundleIdentifier: "test.update",
            name: "Update",
            versionString: "1.0",
            origin: .source(URL(string: "https://filters.test/feed.json")!),
            packageURL: URL(fileURLWithPath: "/tmp/update.ipa"),
            status: .ready,
            signedWith: "Test Identity")
        update.updateAvailableVersion = "2.0"
        let entries = [imported, installed, update]
        let service = LibraryListQueryService()

        func identifiers(for filter: LibraryListFilter, revision: UInt64) async -> [String] {
            await service.sortedEntries(
                entries,
                revision: revision,
                sort: .name,
                filter: filter)
            .map(\.bundleIdentifier)
        }

        let installedIDs = await identifiers(for: .installed, revision: 101)
        let importedIDs = await identifiers(for: .imported, revision: 102)
        let signedIDs = await identifiers(for: .signed, revision: 103)
        let downloadedIDs = await identifiers(for: .downloaded, revision: 104)
        let updateIDs = await identifiers(for: .updates, revision: 105)
        let smartIDs = await identifiers(for: .smart, revision: 106)

        XCTAssertEqual(installedIDs, ["test.installed"])
        XCTAssertEqual(importedIDs, ["test.imported"])
        XCTAssertEqual(signedIDs, ["test.installed", "test.update"])
        XCTAssertEqual(downloadedIDs, ["test.installed", "test.update"])
        XCTAssertEqual(updateIDs, ["test.update"])
        XCTAssertEqual(smartIDs, ["test.imported", "test.update"])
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
