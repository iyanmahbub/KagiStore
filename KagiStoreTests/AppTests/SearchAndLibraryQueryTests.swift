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

        XCTAssertEqual(results.map(\.title), ["Alpha App", "Alpha Cert", "Alpha Source"])
        XCTAssertEqual(results.first?.destination, .app(bundleIdentifier: "test.alpha"))
    }

    func testGamesScopeFiltersCategoryAndPreservesGamesDestination() async {
        let source = AppSource(
            id: URL(string: "https://games.example/feed.json")!,
            name: "Games",
            apps: [
                StoreApp(
                    bundleIdentifier: "org.example.game",
                    name: "Puzzle Game",
                    category: .games,
                    versions: []),
                StoreApp(
                    bundleIdentifier: "org.example.tool",
                    name: "Puzzle Tool",
                    category: .utilities,
                    versions: []),
            ])
        let results = await SearchQueryService.shared.results(
            term: "Puzzle",
            scope: .games,
            sortOrder: .name,
            installedOnly: false,
            catalog: SourceCatalog(sources: [source]),
            library: [],
            sources: [],
            certificateNames: [],
            catalogRevision: 81,
            recordsRevision: 81,
            libraryRevision: 81,
            identityRevision: 81)

        XCTAssertEqual(results.map(\.title), ["Puzzle Game"])
        XCTAssertEqual(results.first?.destination, .game(bundleIdentifier: "org.example.game"))
    }

    func testGlobalGameResultRoutesToGamesAndCategorySearchUsesPublishedMetadata() async {
        let game = StoreApp(bundleIdentifier: "org.example.puzzle", name: "Puzzle", category: .games, versions: [])
        let inferredGame = StoreApp(bundleIdentifier: "org.example.retroarch", name: "RetroArch", category: .other, versions: [])
        let tool = StoreApp(bundleIdentifier: "org.example.tool", name: "Toolkit", category: .utilities, versions: [])
        let catalog = SourceCatalog(sources: [
            AppSource(
                id: URL(string: "https://scope.example/feed.json")!, name: "Scope", apps: [game, inferredGame, tool])
        ])
        let service = SearchQueryService()
        func search(_ term: String, scope: SearchScope) async -> [SearchResult] {
            await service.results(
                term: term, scope: scope, sortOrder: .relevance, installedOnly: false,
                catalog: catalog, library: [], sources: [], certificateNames: [],
                catalogRevision: 310, recordsRevision: 310, libraryRevision: 310, identityRevision: 310)
        }

        let global = await search("Puzzle", scope: .all)
        let inferred = await search("RetroArch", scope: .all)
        let games = await search("games", scope: .games)
        let apps = await search("utilities", scope: .apps)
        XCTAssertEqual(global.first?.destination, .game(bundleIdentifier: game.bundleIdentifier))
        XCTAssertEqual(inferred.first?.destination, .game(bundleIdentifier: inferredGame.bundleIdentifier))
        XCTAssertEqual(games.map(\.title), ["Puzzle", "RetroArch"])
        XCTAssertEqual(apps.map(\.title), ["Toolkit"])
        XCTAssertTrue(SearchScope.all.supportsCatalogFilters)
        XCTAssertTrue(SearchScope.games.supportsCatalogFilters)
        XCTAssertTrue(SearchScope.apps.supportsCatalogFilters)
        XCTAssertFalse(SearchScope.library.supportsCatalogFilters)
        XCTAssertFalse(SearchScope.sources.supportsCatalogFilters)
        XCTAssertFalse(SearchScope.certificates.supportsCatalogFilters)
        XCTAssertFalse(SearchScope.activity.supportsCatalogFilters)
    }

    func testSearchAppliesDeveloperAndReleaseTrackFacetsTogether() async {
        let source = AppSource(
            id: URL(string: "https://search-facets.example/feed.json")!,
            name: "Search facets",
            apps: [
                StoreApp(
                    bundleIdentifier: "org.example.alpha", name: "Alpha Toolkit",
                    developerName: "North Studio", category: .utilities,
                    versions: [
                        AppVersion(
                            versionString: "1.0",
                            links: [
                                AppDownloadLink(url: URL(string: "https://cdn.example/alpha.ipa")!)
                            ]),
                        AppVersion(
                            versionString: "2.0-beta",
                            links: [
                                AppDownloadLink(url: URL(string: "https://cdn.example/alpha-beta.ipa")!)
                            ], channel: "beta"),
                    ]),
                StoreApp(
                    bundleIdentifier: "org.example.beta", name: "Beta Toolkit",
                    developerName: "South Studio", category: .utilities,
                    versions: [
                        AppVersion(
                            versionString: "2.0-beta",
                            links: [
                                AppDownloadLink(url: URL(string: "https://cdn.example/beta-beta.ipa")!)
                            ], channel: "beta")
                    ]),
            ])
        let service = SearchQueryService()
        let results = await service.results(
            term: "Toolkit", scope: .apps, sortOrder: .newest, installedOnly: false,
            catalog: SourceCatalog(sources: [source]), library: [], sources: [],
            certificateNames: [], catalogRevision: 902, recordsRevision: 902,
            libraryRevision: 902, identityRevision: 902,
            developerFilter: " north studio ", releaseTrackFilter: "beta")

        XCTAssertEqual(results.map(\.destination), [.app(bundleIdentifier: "org.example.alpha")])
        XCTAssertNil(results.first?.sortDate)

        let facetBrowse = await service.results(
            term: "", scope: .apps, sortOrder: .name, installedOnly: false,
            catalog: SourceCatalog(sources: [source]), library: [], sources: [],
            certificateNames: [], catalogRevision: 903, recordsRevision: 903,
            libraryRevision: 903, identityRevision: 903,
            categoryFilter: .utilities,
            developerFilter: "north studio", releaseTrackFilter: "beta")
        XCTAssertEqual(facetBrowse.map(\.destination), [.app(bundleIdentifier: "org.example.alpha")])
    }

    func testSearchSuggestionsKeepRecentPriorityExcludeExactMatchesAndRespectLimit() async {
        let catalog = SourceCatalog(sources: [
            AppSource(
                id: URL(string: "https://suggestions.example/feed.json")!, name: "Suggestions",
                apps: [
                    StoreApp(bundleIdentifier: "org.example.nova", name: "Nova Notes", developerName: "Northstar", versions: []),
                    StoreApp(bundleIdentifier: "org.example.north", name: "Northwind", developerName: "Northstar", versions: []),
                ])
        ])
        let service = SearchQueryService()
        let suggestions = await service.suggestions(
            ["Nova", "Nova Notes", "Nova Plus", "Noise"], matching: "nova", catalog: catalog, limit: 3)
        let bounded = await service.suggestions([], matching: "nor", catalog: catalog, limit: 2)
        let empty = await service.suggestions(["Northstar"], matching: "   ", catalog: catalog)
        XCTAssertEqual(suggestions, ["Nova Notes", "Nova Plus"])
        XCTAssertEqual(bounded, ["Northwind", "Northstar"])
        XCTAssertTrue(empty.isEmpty)
    }

    func testGlobalSearchRetainsDistinctLibraryNamesWhenCatalogDidNotMatch() async {
        let bundle = "org.example.shared"
        let catalog = SourceCatalog(sources: [
            AppSource(
                id: URL(string: "https://library-search.example/feed.json")!, name: "Library Search",
                apps: [
                    StoreApp(bundleIdentifier: bundle, name: "Catalog Name", versions: [])
                ])
        ])
        let library = [LibraryEntry(bundleIdentifier: bundle, name: "Local Alias", versionString: "1.0", origin: .file)]
        let service = SearchQueryService()
        func search(_ term: String) async -> [SearchResult] {
            await service.results(
                term: term, scope: .all, sortOrder: .relevance, installedOnly: false,
                catalog: catalog, library: library, sources: [], certificateNames: [],
                catalogRevision: 311, recordsRevision: 311, libraryRevision: 311, identityRevision: 311)
        }
        let alias = await search("Local Alias")
        let shared = await search("org.example.shared")
        XCTAssertEqual(alias.map(\.destination), [.library(bundleIdentifier: bundle)])
        XCTAssertEqual(shared.map(\.destination), [.app(bundleIdentifier: bundle)])
    }

    func testSearchResultKeepsRawIdentitySeparateFromPresentationLocalization() {
        let plain = SearchResult(title: "Tool", subtitle: "App · org.example.tool", destination: .app(bundleIdentifier: "org.example.tool"))
        let localized = SearchResult(
            title: "Tool", subtitle: "App · org.example.tool", destination: .app(bundleIdentifier: "org.example.tool"),
            subtitleKey: "App · %@", subtitleArguments: ["org.example.tool"])
        XCTAssertEqual(plain, localized)
        XCTAssertEqual(Set([plain, localized]).count, 1)
        XCTAssertEqual(localized.subtitle, "App · org.example.tool")
        XCTAssertFalse(localized.localizedSubtitle.isEmpty)
    }

    func testLibrarySearchResultsRetainBundleIdentityForNavigation() async {
        let entry = LibraryEntry(
            bundleIdentifier: "test.local.only",
            name: "Local Only App",
            versionString: "1.2",
            origin: .file)
        let results = await SearchQueryService.shared.results(
            term: "Local Only",
            scope: .library,
            sortOrder: .relevance,
            installedOnly: false,
            catalog: SourceCatalog(sources: []),
            library: [entry],
            sources: [],
            certificateNames: [],
            catalogRevision: 80,
            recordsRevision: 80,
            libraryRevision: 80,
            identityRevision: 80)

        XCTAssertEqual(results.first?.destination, .library(bundleIdentifier: "test.local.only"))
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
                filter: filter
            )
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

    func testLibraryLifecycleFiltersUseRecordedEvidence() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_798_200_000)
        let path = URL(fileURLWithPath: "/tmp/library-lifecycle.ipa")
        let importedLineage = LibraryEntry.PackageLineage(
            operation: .imported, packageSHA256: String(repeating: "1", count: 64))!
        let editedLineage = LibraryEntry.PackageLineage(
            operation: .edited, packageSHA256: String(repeating: "2", count: 64))!
        func entry(
            _ id: String, origin: LibraryEntry.Origin = .link,
            packageURL: URL? = nil, status: LibraryEntry.Status = .ready,
            signedWith: String? = "Known", lastError: String? = nil,
            expiry: Date? = nil, update: String? = nil,
            skipped: String? = nil, muted: Bool = false,
            lineage: [LibraryEntry.PackageLineage] = []
        ) -> LibraryEntry {
            var value = LibraryEntry(
                bundleIdentifier: "test.\(id)", name: id, versionString: "1.0", origin: origin,
                packageURL: packageURL, status: status, profileExpiry: expiry,
                signedWith: signedWith, lastError: lastError, packageLineage: lineage)
            value.updateAvailableVersion = update
            value.skippedVersion = skipped
            value.updatesIgnored = muted
            return value
        }
        let entries = [
            entry("imported", origin: .file, packageURL: path, signedWith: " \n", lineage: [importedLineage]),
            entry("downloaded", origin: .source(URL(string: "https://filters.test/feed")!)),
            entry("retained", packageURL: path, signedWith: nil, lastError: "  ", lineage: [editedLineage]),
            entry("failed", lastError: "signature verification failed"),
            entry("explicit-failed", status: .failed),
            entry("expired", expiry: now.addingTimeInterval(-60)),
            entry("soon", expiry: now.addingTimeInterval(2 * 86_400)),
            entry("valid", expiry: now.addingTimeInterval(10 * 86_400)),
            entry("update", update: "2.0"),
            entry("skipped", update: "2.0", skipped: "2.0"),
            entry("muted", update: "2.0", muted: true),
            entry("outdated", update: "0.9"),
            entry("invalid", update: "invalid"),
            entry("legacy", packageURL: path, signedWith: nil),
            entry("remote-path", packageURL: URL(string: "https://filters.test/not-local.ipa")!),
        ]
        let service = LibraryListQueryService()
        func ids(_ filter: LibraryListFilter) async -> Set<String> {
            let result = await service.sortedEntries(
                entries, revision: 401, sort: .name, filter: filter, now: now, calendar: calendar)
            return Set(result.map(\.bundleIdentifier))
        }

        let unsigned = await ids(.unsigned)
        let signed = await ids(.signed)
        let retained = await ids(.retained)
        let downloaded = await ids(.downloaded)
        let failed = await ids(.failed)
        let expiring = await ids(.expiring)
        let updates = await ids(.updates)
        let smart = await ids(.smart)
        XCTAssertEqual(unsigned, ["test.imported", "test.retained", "test.legacy"])
        XCTAssertFalse(signed.contains("test.imported"))
        XCTAssertTrue(signed.contains("test.downloaded"))
        XCTAssertEqual(retained, ["test.imported", "test.retained", "test.legacy"])
        XCTAssertEqual(downloaded, ["test.downloaded", "test.legacy"])
        XCTAssertEqual(failed, ["test.failed", "test.explicit-failed"])
        XCTAssertEqual(expiring, ["test.expired", "test.soon"])
        XCTAssertEqual(updates, ["test.update"])
        XCTAssertEqual(smart, ["test.imported", "test.failed", "test.explicit-failed", "test.expired", "test.soon", "test.update"])
        XCTAssertNotNil(LibraryListFilter.unsigned.explanation)
        XCTAssertEqual(LibraryListFilter.smart.emptyTitle, "Nothing needs attention")
    }

    func testLibraryExpiryCacheInvalidatesAtCalendarDayWithSameRevision() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_798_200_000)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        let expiry = calendar.date(byAdding: .day, value: 4, to: now)!
        let entry = LibraryEntry(
            bundleIdentifier: "test.expiry", name: "Expiry", versionString: "1.0", origin: .link,
            profileExpiry: expiry, signedWith: "Known")
        let service = LibraryListQueryService()
        let before = await service.sortedEntries(
            [entry], revision: 402, sort: .name, filter: .expiring, now: now, calendar: calendar)
        let after = await service.sortedEntries(
            [entry], revision: 402, sort: .name, filter: .expiring, now: tomorrow, calendar: calendar)
        XCTAssertTrue(before.isEmpty)
        XCTAssertEqual(after.map(\.bundleIdentifier), [entry.bundleIdentifier])
    }

    func testQuickActionsPrioritizeFailuresAndDeduplicateSigningHistory() {
        let shared = UUID()
        let queueOnly = UUID()
        let historyOnly = UUID()
        let failures = QuickActionsSummary.failureCount(
            queueIDs: [shared, queueOnly, shared], signingHistoryIDs: [shared, historyOnly])
        XCTAssertEqual(failures, 3)
        XCTAssertEqual(
            QuickActionsSummary.activeCount([
                .queued, .running(received: 1, total: 2), .paused(received: 1, total: 2), .verifying,
                .finished(URL(fileURLWithPath: "/tmp/finished.ipa")), .failed("failed"), .cancelled,
            ]), 4)
        XCTAssertEqual(
            QuickActionsSummary(
                activeImports: 1, activeOperations: 2, failedOperations: failures,
                hasUsableIdentity: false
            ).activity, .failed(3))
        XCTAssertEqual(
            QuickActionsSummary(
                activeImports: 0, activeOperations: 2, failedOperations: 0,
                hasUsableIdentity: true
            ).activity, .active(2))
        XCTAssertEqual(
            QuickActionsSummary(
                activeImports: 0, activeOperations: 0, failedOperations: 0,
                hasUsableIdentity: false
            ).activity, .idle)
    }

    func testLibrarySearchMatchesSafeMetadataAndCombinesWithFilters() async {
        let feed = URL(string: "https://library-metadata.example/feed.json?token=private-marker")!
        var first = LibraryEntry(
            bundleIdentifier: "org.example.alpha", name: "Alpha", versionString: "1.2",
            origin: .file, signedWith: "Northstar Identity")
        first.sourceProvenance = LibraryEntry.SourceProvenance(
            feedID: feed, appRecordID: "published-record", version: "1.2", linkID: "stable-link")
        let second = LibraryEntry(
            bundleIdentifier: "org.example.beta", name: "Beta", versionString: "2.0",
            origin: .file, status: .installed, installedVersionString: "1.9")
        let service = LibraryListQueryService()
        func search(_ term: String, filter: LibraryListFilter = .all) async -> [String] {
            await service.sortedEntries([first, second], revision: 312, sort: .name, filter: filter, query: term)
                .map(\.bundleIdentifier)
        }

        let signer = await search("northstar")
        let bundle = await search("org.example.beta")
        let installedVersion = await search("1.9")
        let provenance = await search("published-record")
        let host = await search("library-metadata.example")
        let secret = await search("private-marker")
        let filtered = await search("alpha", filter: .installed)
        let trimmed = await search("  beta  ")
        XCTAssertEqual(signer, [first.bundleIdentifier])
        XCTAssertEqual(bundle, [second.bundleIdentifier])
        XCTAssertEqual(installedVersion, [second.bundleIdentifier])
        XCTAssertEqual(provenance, [first.bundleIdentifier])
        XCTAssertEqual(host, [first.bundleIdentifier])
        XCTAssertTrue(secret.isEmpty)
        XCTAssertTrue(filtered.isEmpty)
        XCTAssertEqual(trimmed, [second.bundleIdentifier])
    }

    func testLibraryIconsRequireExactSourceProvenanceInsteadOfBundleCoincidence() {
        let feed = URL(string: "https://icons.example/feed.json")!
        let other = URL(string: "https://other-icons.example/feed.json")!
        let icon = URL(string: "https://icons.example/app.png")!
        let app = StoreApp(bundleIdentifier: "org.example.icon", name: "Icon", iconURL: icon, versions: [])
        let catalog = SourceCatalog(sources: [AppSource(id: feed, name: "Icons", apps: [app])])
        let local = LibraryEntry(bundleIdentifier: app.bundleIdentifier, name: app.name, versionString: "1", origin: .file)
        let linked = LibraryEntry(bundleIdentifier: app.bundleIdentifier, name: app.name, versionString: "1", origin: .source(feed))
        let stale = LibraryEntry(bundleIdentifier: app.bundleIdentifier, name: app.name, versionString: "1", origin: .source(other))
        var attributed = local
        attributed.sourceProvenance = LibraryEntry.SourceProvenance(
            feedID: feed, appRecordID: "record", version: "1", linkID: "link")
        XCTAssertNil(LibraryIconResolver.url(for: local, catalog: catalog))
        XCTAssertEqual(LibraryIconResolver.url(for: linked, catalog: catalog), icon)
        XCTAssertNil(LibraryIconResolver.url(for: stale, catalog: catalog))
        XCTAssertEqual(LibraryIconResolver.url(for: attributed, catalog: catalog), icon)
    }

    func testLibraryPinsAndFavoritesPersistAsPriorityGroups() async {
        let alpha = LibraryEntry(
            bundleIdentifier: "org.example.alpha", name: "Alpha",
            versionString: "1.0", origin: .file)
        var beta = LibraryEntry(
            bundleIdentifier: "org.example.beta", name: "Beta",
            versionString: "1.0", origin: .file)
        var gamma = LibraryEntry(
            bundleIdentifier: "org.example.gamma", name: "Gamma",
            versionString: "1.0", origin: .file)
        beta.isFavorite = true
        gamma.isPinned = true

        let result = await LibraryListQueryService().sortedEntries(
            [alpha, beta, gamma], revision: 91, sort: .name)
        XCTAssertEqual(
            result.map(\.bundleIdentifier),
            [
                "org.example.gamma", "org.example.beta", "org.example.alpha",
            ])
    }

    func testAppSearchMatchesPublishedDeveloperAndSubtitle() async {
        let feedURL = URL(string: "https://metadata.test/feed.json")!
        let app = StoreApp(
            bundleIdentifier: "org.example.reader",
            name: "Quiet Reader",
            subtitle: "Offline EPUB and PDF library",
            developerName: "Northstar Studio",
            category: .productivity,
            versions: [])
        let catalog = SourceCatalog(sources: [AppSource(id: feedURL, name: "Metadata", apps: [app])])

        func search(_ term: String) async -> [SearchResult] {
            await SearchQueryService().results(
                term: term, scope: .apps, sortOrder: .relevance, installedOnly: false,
                catalog: catalog, library: [],
                sources: [SourceRecord(feedURL: feedURL, displayName: "Metadata")],
                certificateNames: [], catalogRevision: 301, recordsRevision: 301,
                libraryRevision: 301, identityRevision: 301)
        }

        let developerMatches = await search("northstar")
        let subtitleMatches = await search("EPUB")
        let absentMatches = await search("unpublished")
        XCTAssertEqual(developerMatches.map(\.title), ["Quiet Reader"])
        XCTAssertNil(developerMatches.first?.sourceID)
        XCTAssertEqual(subtitleMatches.map(\.title), ["Quiet Reader"])
        XCTAssertTrue(absentMatches.isEmpty)
    }

    func testSearchSourceAndCompatibilityFiltersRetainSourceIdentity() async {
        let preferredURL = URL(string: "https://preferred.test/feed.json")!
        let otherURL = URL(string: "https://other.test/feed.json")!
        let app = StoreApp(
            bundleIdentifier: "org.example.filterable",
            name: "Filterable App",
            category: .utilities,
            versions: [AppVersion(versionString: "2.0", links: [], minOSVersion: "17.0")])
        let catalog = SourceCatalog(sources: [
            AppSource(id: preferredURL, name: "Preferred", apps: [app]),
            AppSource(id: otherURL, name: "Other", apps: [app]),
        ])
        let result = await SearchQueryService().results(
            term: "Filterable", scope: .apps, sortOrder: .relevance, installedOnly: false,
            catalog: catalog, library: [], sources: [], certificateNames: [],
            catalogRevision: 302, recordsRevision: 302, libraryRevision: 302,
            identityRevision: 302, sourceFilter: otherURL,
            compatibilityFilter: .compatible, currentOSVersion: "17.2")

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.sourceID, otherURL)
        XCTAssertTrue(result.contains { $0.destination == .app(bundleIdentifier: app.bundleIdentifier) })
    }

    func testSearchCategoryCompatibilityAndNewestSortFiltersCatalogEntries() async {
        let feedURL = URL(string: "https://filters.example/apps.json")!
        let catalog = SourceCatalog(sources: [
            AppSource(
                id: feedURL, name: "Filters",
                apps: [
                    StoreApp(
                        bundleIdentifier: "org.example.game", name: "Search Game",
                        category: .games,
                        versions: [
                            AppVersion(
                                versionString: "1.0", date: Date(timeIntervalSince1970: 100),
                                links: [], minOSVersion: "17.0")
                        ]),
                    StoreApp(
                        bundleIdentifier: "org.example.tool", name: "Search Tool",
                        category: .utilities,
                        versions: [
                            AppVersion(
                                versionString: "2.0", date: Date(timeIntervalSince1970: 200),
                                links: [], minOSVersion: "18.0")
                        ]),
                ])
        ])
        let service = SearchQueryService()
        func query(
            category: AppCategory?, compatibility: SearchCompatibilityFilter,
            currentOS: String, order: SearchSortOrder = .newest
        ) async -> [SearchResult] {
            await service.results(
                term: "Search", scope: .apps, sortOrder: order, installedOnly: false,
                catalog: catalog, library: [], sources: [], certificateNames: [],
                catalogRevision: 306, recordsRevision: 306, libraryRevision: 306,
                identityRevision: 306, categoryFilter: category,
                compatibilityFilter: compatibility, currentOSVersion: currentOS)
        }

        let games = await query(category: .games, compatibility: .compatible, currentOS: "17.2")
        let incompatible = await query(category: nil, compatibility: .incompatible, currentOS: "17.2")
        let newest = await query(category: nil, compatibility: .all, currentOS: "17.2")
        XCTAssertEqual(games.map(\.title), ["Search Game"])
        XCTAssertEqual(incompatible.map(\.title), ["Search Tool"])
        XCTAssertEqual(newest.map(\.title), ["Search Tool", "Search Game"])
    }

    func testSourceSearchDoesNotIndexURLQueryParameters() async {
        let feedURL = URL(string: "https://private-feed.example/apps.json?token=secret-marker")!
        let results = await SearchQueryService().results(
            term: "secret-marker", scope: .sources, sortOrder: .relevance, installedOnly: false,
            catalog: SourceCatalog(sources: []), library: [],
            sources: [SourceRecord(feedURL: feedURL, displayName: "Private Feed")],
            certificateNames: [], catalogRevision: 305, recordsRevision: 305,
            libraryRevision: 305, identityRevision: 305)
        XCTAssertTrue(results.isEmpty)
    }

    func testActivityRowResolverRoutesStableIDsAndWaitsForHistoryLoad() {
        let downloadID = UUID()
        let signingID = UUID()
        XCTAssertEqual(
            ActivityRowResolver.resolve(
                downloadID.uuidString, downloadIDs: [downloadID], signingHistoryIDs: [],
                signingHistoryLoaded: false),
            .download(downloadID))
        XCTAssertEqual(
            ActivityRowResolver.resolve(
                signingID.uuidString, downloadIDs: [], signingHistoryIDs: [signingID],
                signingHistoryLoaded: true),
            .signing(signingID))
        XCTAssertEqual(
            ActivityRowResolver.resolve(
                signingID.uuidString, downloadIDs: [], signingHistoryIDs: [],
                signingHistoryLoaded: false),
            .waitingForSigningHistory)
        XCTAssertEqual(
            ActivityRowResolver.resolve(
                signingID.uuidString, downloadIDs: [], signingHistoryIDs: [],
                signingHistoryLoaded: true),
            .missing)
        XCTAssertEqual(
            ActivityRowResolver.resolve(
                "not-a-uuid", downloadIDs: [], signingHistoryIDs: [],
                signingHistoryLoaded: true),
            .invalid)
    }

    func testActivitySearchPreservesActivityIdentityWithoutExposingDiagnostics() async {
        let activityID = UUID().uuidString
        let record = SearchActivityRecord(
            id: activityID, title: "Quiet Reader", searchableText: "Quiet Reader 2.0 Northstar",
            status: "OTA handoff accepted", updatedAt: Date(timeIntervalSince1970: 100))
        let result = await SearchQueryService().results(
            term: "northstar", scope: .activity, sortOrder: .newest, installedOnly: false,
            catalog: SourceCatalog(sources: []), library: [], sources: [], certificateNames: [],
            catalogRevision: 303, recordsRevision: 303, libraryRevision: 303,
            identityRevision: 303, activityRecords: [record], activityRevision: activityID)

        XCTAssertEqual(result.first?.destination, .activity(activityID))
        XCTAssertEqual(result.first?.subtitle, "OTA handoff accepted")

        let statusMatches = await SearchQueryService().results(
            term: "handoff", scope: .activity, sortOrder: .relevance, installedOnly: false,
            catalog: SourceCatalog(sources: []), library: [], sources: [], certificateNames: [],
            catalogRevision: 304, recordsRevision: 304, libraryRevision: 304,
            identityRevision: 304, activityRecords: [record], activityRevision: activityID)
        XCTAssertEqual(statusMatches.first?.destination, .activity(activityID))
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
    func testRecentSearchesTrimDeduplicateCapRemoveAndClear() {
        let suiteName = "RecentSearchesStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = RecentSearchesStore(defaults: defaults, storageKey: "terms", limit: 3)
        store.record("  Alpha  ")
        store.record("Beta")
        store.record("alpha")
        XCTAssertEqual(store.terms, ["alpha", "Beta"])

        store.record("Gamma")
        store.record("Delta")
        XCTAssertEqual(store.terms, ["Delta", "Gamma", "alpha"])
        XCTAssertEqual(defaults.stringArray(forKey: "terms"), store.terms)

        store.remove("Gamma")
        XCTAssertEqual(store.terms, ["Delta", "alpha"])
        store.clear()
        XCTAssertTrue(store.terms.isEmpty)
        XCTAssertNil(defaults.stringArray(forKey: "terms"))
    }

    func testRecentSearchesNormalizeLegacyPersistedTermsOnLoad() {
        let suiteName = "RecentSearchesLegacyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set([" Alpha ", "alpha", "", "Beta", "Gamma"], forKey: "terms")

        let store = RecentSearchesStore(defaults: defaults, storageKey: "terms", limit: 2)

        XCTAssertEqual(store.terms, ["Alpha", "Beta"])
        XCTAssertEqual(defaults.stringArray(forKey: "terms"), ["Alpha", "Beta"])
        store.remove("ALPHA")
        XCTAssertEqual(store.terms, ["Beta"])
    }

    func testSearchResultIdentitySeparatesEveryDestinationType() {
        let bundleID = "org.example.shared"
        let sourceURL = URL(string: "https://search-identity.test/feed.json")!
        let results = [
            SearchResult(title: "App", subtitle: "App", destination: .app(bundleIdentifier: bundleID)),
            SearchResult(title: "Game", subtitle: "Game", destination: .game(bundleIdentifier: bundleID)),
            SearchResult(title: "Library", subtitle: "Library", destination: .library(bundleIdentifier: bundleID)),
            SearchResult(title: "Source", subtitle: "Source", destination: .source(sourceURL)),
            SearchResult(title: "Certificate", subtitle: "Certificate", destination: .certificate("Developer")),
            SearchResult(title: "Activity", subtitle: "Activity", destination: .activity("activity-1")),
        ]

        XCTAssertEqual(Set(results.map(\.id)).count, results.count)
        XCTAssertEqual(results[0].id, "app:\(bundleID)")
        XCTAssertEqual(results[1].id, "game:\(bundleID)")
        XCTAssertEqual(results[2].id, "library:\(bundleID)")
        XCTAssertTrue(results[3].id.hasPrefix("source:"))
        XCTAssertEqual(results[3].id.count, "source:".count + 64)
        XCTAssertFalse(results[3].id.contains(sourceURL.absoluteString))
        XCTAssertEqual(results[4].id, "certificate:Developer")
        XCTAssertEqual(results[5].id, "activity:activity-1")
    }

    func testSourceSearchDoesNotIndexPotentiallySecretURLPathsOrQueries() async {
        let feedURL = URL(string: "https://private-search.example/secret-path-token/feed.json?access_token=secret-query-token")!
        let source = SourceRecord(feedURL: feedURL, displayName: "Private Feed")
        let service = SearchQueryService()

        func search(_ term: String, revision: UInt64) async -> [SearchResult] {
            await service.results(
                term: term, scope: .sources, sortOrder: .relevance, installedOnly: false,
                catalog: SourceCatalog(sources: []), library: [], sources: [source],
                certificateNames: [], catalogRevision: revision, recordsRevision: revision,
                libraryRevision: revision, identityRevision: revision)
        }

        let hostMatches = await search("private-search.example", revision: 1201)
        let pathMatches = await search("secret-path-token", revision: 1202)
        let queryMatches = await search("secret-query-token", revision: 1203)
        XCTAssertEqual(hostMatches.map(\.title), ["Private Feed"])
        XCTAssertTrue(pathMatches.isEmpty)
        XCTAssertTrue(queryMatches.isEmpty)
    }

    func testEmptyAllScopeCatalogFacetsDoNotLeakOtherSearchDomains() async {
        let catalog = SourceCatalog(sources: [
            AppSource(
                id: URL(string: "https://facet-isolation.example/feed.json")!,
                name: "Facet Isolation",
                apps: [
                    StoreApp(bundleIdentifier: "org.example.utility", name: "Utility", category: .utilities, versions: []),
                    StoreApp(bundleIdentifier: "org.example.game", name: "Game", category: .games, versions: []),
                ])
        ])
        let library = [
            LibraryEntry(
                bundleIdentifier: "org.example.local", name: "Local Package",
                versionString: "1.0", origin: .file)
        ]
        let sources = [
            SourceRecord(
                feedURL: URL(string: "https://other-source.example/feed.json")!,
                displayName: "Other Source")
        ]
        let activity = [
            SearchActivityRecord(
                id: "activity-empty-facet", title: "Old Download",
                searchableText: "download", status: "Completed", updatedAt: nil)
        ]
        let results = await SearchQueryService().results(
            term: "", scope: .all, sortOrder: .name, installedOnly: false,
            catalog: catalog, library: library, sources: sources,
            certificateNames: ["Signing Certificate"],
            catalogRevision: 1301, recordsRevision: 1301,
            libraryRevision: 1301, identityRevision: 1301,
            categoryFilter: .utilities, activityRecords: activity,
            activityRevision: "facet-isolation")

        XCTAssertEqual(results.map(\.destination), [.app(bundleIdentifier: "org.example.utility")])
    }

}
