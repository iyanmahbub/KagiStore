//
//  StorefrontCatalogTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class StorefrontCatalogTests: XCTestCase {
    func testFeaturedAndRecentShelvesUsePublishedCatalogMetadata() {
        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_800_000_000)
        let source = AppSource(
            id: URL(string: "https://feed.example/apps.json")!,
            name: "Example",
            apps: [
                app("com.example.featured", name: "Featured", featured: true, date: newerDate),
                app("com.example.recent", name: "Recent", featured: false, date: olderDate),
                app("com.example.undated", name: "Undated", featured: true, date: nil),
            ])
        let catalog = SourceCatalog(sources: [source])

        XCTAssertEqual(
            catalog.featuredEntries().map(\.app.bundleIdentifier),
            ["com.example.featured", "com.example.undated"])
        XCTAssertEqual(
            catalog.recentlyUpdatedEntries().map(\.app.bundleIdentifier),
            ["com.example.featured", "com.example.recent"])
        XCTAssertEqual(catalog.recentlyUpdatedEntries(limit: 1).count, 1)
        XCTAssertTrue(catalog.recentlyUpdatedEntries(limit: 0).isEmpty)
    }

    func testCatalogMergeDeduplicatesVersionsAndScreenshotsWithoutChangingFirstSeenOrder() {
        let firstFeed = URL(string: "https://first.example/feed.json")!
        let secondFeed = URL(string: "https://second.example/feed.json")!
        let firstShot = URL(string: "https://images.example/first.png")!
        let sharedShot = URL(string: "https://images.example/shared.png")!
        let secondShot = URL(string: "https://images.example/second.png")!
        let firstVersion = AppVersion(
            versionString: "1.0",
            links: [
                AppDownloadLink(url: URL(string: "https://cdn.example/one.ipa")!)
            ])
        let sharedVersion = AppVersion(
            versionString: "2.0",
            links: [
                AppDownloadLink(url: URL(string: "https://cdn.example/two.ipa")!)
            ])
        let first = StoreApp(
            bundleIdentifier: "com.example.merge", name: "Merge",
            screenshots: [firstShot, sharedShot],
            versions: [firstVersion, sharedVersion])
        let second = StoreApp(
            bundleIdentifier: "com.example.merge", name: "Mirror",
            screenshots: [sharedShot, secondShot],
            versions: [sharedVersion, firstVersion])
        let catalog = SourceCatalog(sources: [
            AppSource(id: firstFeed, name: "First", apps: [first]),
            AppSource(id: secondFeed, name: "Second", apps: [second]),
        ])

        let merged = catalog.entry(bundleIdentifier: "com.example.merge")?.app
        XCTAssertEqual(merged?.versions, [sharedVersion, firstVersion])
        XCTAssertEqual(merged?.screenshots, [firstShot, sharedShot, secondShot])
    }

    func testDuplicatePublicationsFromOneFeedDoNotDuplicateSourceProvenance() {
        let firstURL = URL(string: "https://one.example/feed.json")!
        let secondURL = URL(string: "https://two.example/feed.json")!
        let first = app("com.example.shared", name: "Shared", date: Date(timeIntervalSince1970: 10))
        let duplicate = app("com.example.shared", name: "Shared duplicate", date: Date(timeIntervalSince1970: 20))
        let mirror = app("com.example.shared", name: "Shared mirror", date: Date(timeIntervalSince1970: 30))
        let catalog = SourceCatalog(sources: [
            AppSource(id: firstURL, name: "First", apps: [first, duplicate]),
            AppSource(id: secondURL, name: "Second", apps: [mirror]),
        ])

        XCTAssertEqual(
            catalog.entry(bundleIdentifier: "com.example.shared")?.sources,
            [firstURL, secondURL])
        XCTAssertEqual(catalog.appCount, 1)
    }

    func testCatalogSearchMatchesCategoriesWithoutLosingSelectedCategoryScope() {
        let source = AppSource(
            id: URL(string: "https://category.example/feed.json")!, name: "Category",
            apps: [
                app("com.example.game", name: "Puzzle", category: .games),
                app("com.example.utility", name: "Toolkit", category: .utilities),
            ])
        let catalog = SourceCatalog(sources: [source])

        XCTAssertEqual(catalog.search("GAMES").map(\.app.bundleIdentifier), ["com.example.game"])
        XCTAssertEqual(catalog.search("utilities", category: .utilities).map(\.app.bundleIdentifier), ["com.example.utility"])
        XCTAssertTrue(catalog.search("games", category: .utilities).isEmpty)
        XCTAssertTrue(AppCategory.games.matchesSearchTerm("game"))
        XCTAssertFalse(AppCategory.games.matchesSearchTerm("not-a-category"))
    }

    func testEditorialHeroPrefersFeaturedArtworkThenIconsThenCatalogFallback() {
        let artwork = URL(string: "https://images.example/hero.png")!
        let icon = URL(string: "https://images.example/icon.png")!
        let source = AppSource(
            id: URL(string: "https://feed.example/apps.json")!, name: "Example",
            apps: [
                app("com.example.a", name: "A", featured: true),
                app("com.example.b", name: "B", featured: true, icon: icon),
                app("com.example.c", name: "C", featured: true, screenshots: [artwork]),
                app("com.example.d", name: "D", date: Date(timeIntervalSince1970: 1_800_000_000), screenshots: [artwork]),
            ])
        let catalog = SourceCatalog(sources: [source])
        XCTAssertEqual(catalog.editorial.hero?.entry.app.bundleIdentifier, "com.example.c")
        XCTAssertEqual(catalog.editorial.hero?.kind, .featured)

        let noFeatured = SourceCatalog(sources: [
            AppSource(
                id: source.id, name: source.name,
                apps: [
                    app("com.example.a", name: "A"),
                    app("com.example.b", name: "B", date: Date(timeIntervalSince1970: 1_800_000_000)),
                ])
        ])
        XCTAssertEqual(noFeatured.editorial.hero?.entry.app.bundleIdentifier, "com.example.b")
        XCTAssertEqual(noFeatured.editorial.hero?.kind, .recent)

        let undated = SourceCatalog(sources: [
            AppSource(
                id: source.id, name: source.name,
                apps: [
                    app("com.example.a", name: "A"), app("com.example.b", name: "B", icon: icon),
                ])
        ])
        XCTAssertEqual(undated.editorial.hero?.entry.app.bundleIdentifier, "com.example.b")
        XCTAssertEqual(undated.editorial.hero?.kind, .catalog)
        XCTAssertNil(SourceCatalog(sources: []).editorial.hero)
    }

    func testNewAndNoteworthyRequiresPublisherFeatureAndAReleaseInThePast30Days() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 24 * 60 * 60
        let source = AppSource(
            id: URL(string: "https://feed.example/apps.json")!, name: "Example",
            apps: [
                app("com.example.boundary", name: "Boundary", featured: true, date: now.addingTimeInterval(-30 * day)),
                app("com.example.old", name: "Old", featured: true, date: now.addingTimeInterval(-30 * day - 1)),
                app("com.example.future", name: "Future", featured: true, date: now.addingTimeInterval(1)),
                app("com.example.undated", name: "Undated", featured: true),
                app("com.example.unfeatured", name: "Unfeatured", date: now),
                app("com.example.now", name: "Now", featured: true, date: now),
            ])
        let catalog = SourceCatalog(sources: [source], referenceDate: now)
        XCTAssertEqual(
            catalog.editorial.newAndNoteworthy.map(\.app.bundleIdentifier),
            [
                "com.example.now", "com.example.boundary",
            ])
        XCTAssertEqual(
            catalog.editorial.recent.map(\.app.bundleIdentifier),
            [
                "com.example.future", "com.example.now", "com.example.unfeatured", "com.example.boundary", "com.example.old",
            ])
    }

    func testPublisherCollectionsGroupCaseInsensitivelyAndRequireMultipleDistinctApps() {
        let source = AppSource(
            id: URL(string: "https://feed.example/apps.json")!, name: "Example",
            apps: [
                app("com.example.a", name: "A", developer: " Studio "),
                app("com.example.b", name: "B", developer: "studio"),
                app("com.example.c", name: "C", developer: "Solo"),
                app("com.example.d", name: "D", developer: " "),
            ])
        let catalog = SourceCatalog(sources: [source])
        XCTAssertEqual(catalog.editorial.publishers.map(\.name), ["Studio"])
        XCTAssertEqual(
            catalog.editorial.publishers.first?.entries.map(\.app.bundleIdentifier),
            [
                "com.example.a", "com.example.b",
            ])
        XCTAssertEqual(catalog.editorial.publishers.first?.id, "studio")
    }

    func testMirroredNewsIsDeduplicatedWithoutCollapsingDistinctStoriesWithTheSameID() {
        let first = SourceNewsItem(id: "shared", title: "First", date: Date(timeIntervalSince1970: 10))
        let second = SourceNewsItem(id: "shared", title: "Second", date: Date(timeIntervalSince1970: 20))
        let catalog = SourceCatalog(sources: [
            AppSource(id: URL(string: "https://one.example/feed.json")!, name: "One", news: [first, second]),
            AppSource(id: URL(string: "https://two.example/feed.json")!, name: "Two", news: [first]),
        ])
        XCTAssertEqual(catalog.news(), [second, first])
    }

    func testCategoryEditorialIsScopedAndEmptyCategoriesAreSafe() {
        let source = AppSource(
            id: URL(string: "https://feed.example/apps.json")!, name: "Example",
            apps: [
                app("com.example.game", name: "Game", featured: true, category: .games),
                app("com.example.utility", name: "Utility", featured: true, category: .utilities),
            ])
        let catalog = SourceCatalog(sources: [source])
        XCTAssertEqual(catalog.editorial(category: .games).featured.map(\.app.bundleIdentifier), ["com.example.game"])
        XCTAssertEqual(catalog.editorial(category: .utilities).hero?.entry.app.bundleIdentifier, "com.example.utility")
        XCTAssertNil(catalog.editorial(category: .education).hero)
        XCTAssertTrue(catalog.editorial(category: .education).publishers.isEmpty)
    }

    func testFeaturedFlagSurvivesCatalogMergeAcrossSources() {
        let featured = app(
            "com.example.shared",
            name: "Shared",
            featured: true,
            date: Date(timeIntervalSince1970: 1_800_000_000))
        let mirror = app(
            "com.example.shared",
            name: "Shared mirror",
            featured: false,
            date: Date(timeIntervalSince1970: 1_700_000_000))
        let catalog = SourceCatalog(sources: [
            AppSource(
                id: URL(string: "https://one.example/feed.json")!,
                name: "One",
                apps: [featured]),
            AppSource(
                id: URL(string: "https://two.example/feed.json")!,
                name: "Two",
                apps: [mirror]),
        ])

        XCTAssertEqual(catalog.featuredEntries().map(\.app.bundleIdentifier), ["com.example.shared"])
        let reversed = SourceCatalog(sources: [
            AppSource(id: URL(string: "https://two.example/feed.json")!, name: "Two", apps: [mirror]),
            AppSource(id: URL(string: "https://one.example/feed.json")!, name: "One", apps: [featured]),
        ])
        XCTAssertEqual(reversed.featuredEntries().map(\.app.bundleIdentifier), ["com.example.shared"])
    }

    func testNumericUpdateOrderingAndConflictingBundlePublicationsStayExplicit() {
        let olderFeed = URL(string: "https://older.example/feed.json")!
        let newerFeed = URL(string: "https://newer.example/feed.json")!
        let olderPackage = AppDownloadLink(
            url: URL(string: "https://cdn.older.example/app.ipa")!,
            size: 100, checksum: String(repeating: "1", count: 64))
        let newerPackageA = AppDownloadLink(
            url: URL(string: "https://cdn.a.example/app.ipa")!,
            size: 200, checksum: String(repeating: "2", count: 64))
        let newerPackageB = AppDownloadLink(
            url: URL(string: "https://cdn.b.example/app.ipa")!,
            size: 200, checksum: String(repeating: "3", count: 64))
        let oldPublication = StoreApp(
            bundleIdentifier: "com.example.shared", name: "Shared",
            versions: [AppVersion(versionString: "1.9.0", links: [olderPackage])])
        let newPublicationA = StoreApp(
            bundleIdentifier: "com.example.shared", name: "Shared",
            versions: [AppVersion(versionString: "1.10.0", links: [newerPackageA])])
        let newPublicationB = StoreApp(
            bundleIdentifier: "com.example.shared", name: "Shared mirror",
            versions: [AppVersion(versionString: "1.10.0", links: [newerPackageB])])
        let catalog = SourceCatalog(sources: [
            AppSource(id: olderFeed, name: "Older", apps: [oldPublication]),
            AppSource(id: newerFeed, name: "Newer", apps: [newPublicationA]),
            AppSource(
                id: URL(string: "https://mirror.example/feed.json")!,
                name: "Mirror", apps: [newPublicationB]),
        ])

        XCTAssertEqual(catalog.appCount, 1, "bundle identifiers merge into one catalog entry")
        XCTAssertEqual(catalog.entry(bundleIdentifier: "com.example.shared")?.newestVersion?.versionString, "1.10.0")
        let exactRelease = catalog.publications(
            bundleIdentifier: "com.example.shared", versionString: "1.10.0")
        XCTAssertEqual(exactRelease.count, 2, "conflicting publishers remain separate choices")
        XCTAssertEqual(
            Set(exactRelease.compactMap(\.link.checksum)),
            Set([
                String(repeating: "2", count: 64), String(repeating: "3", count: 64),
            ]))
    }

    func testCatalogKeepsKnownReleaseDateWhenVersionsMatch() {
        let publishedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let first = app("com.example.version", name: "Versioned", featured: false, date: nil)
        let second = app("com.example.version", name: "Versioned", featured: false, date: publishedAt)
        let catalog = SourceCatalog(sources: [
            AppSource(id: URL(string: "https://one.example/feed.json")!, name: "One", apps: [first]),
            AppSource(id: URL(string: "https://two.example/feed.json")!, name: "Two", apps: [second]),
        ])

        XCTAssertEqual(catalog.recentlyUpdatedEntries().first?.newestVersion?.date, publishedAt)
    }

    func testPublicationsPreserveFeedAndSelectedSignedLinkIdentityDeterministically() {
        let firstURL = URL(string: "https://one.example/feed.json")!
        let secondURL = URL(string: "https://two.example/feed.json")!
        let firstLink = AppDownloadLink(
            url: URL(string: "https://cdn.example/app.ipa?token=expired-a")!,
            size: 42, checksum: String(repeating: "a", count: 64))
        let secondLink = AppDownloadLink(
            url: URL(string: "https://cdn.example/app.ipa?token=rotated-b")!,
            size: 42, checksum: String(repeating: "a", count: 64))
        func app(link: AppDownloadLink) -> StoreApp {
            StoreApp(
                bundleIdentifier: "com.example.shared", name: "Shared",
                versions: [AppVersion(versionString: "2.0", links: [link])])
        }
        let catalog = SourceCatalog(sources: [
            AppSource(id: firstURL, name: "First", apps: [app(link: firstLink)]),
            AppSource(id: secondURL, name: "Second", apps: [app(link: secondLink)]),
        ])

        let matches = catalog.publications(
            bundleIdentifier: "com.example.shared", versionString: "2.0", matching: firstLink)
        XCTAssertEqual(matches.map(\.source.id), [firstURL, secondURL])
        XCTAssertEqual(matches.map(\.link.url), [firstLink.url, secondLink.url])
        XCTAssertEqual(
            matches.map(\.app.bundleIdentifier),
            [
                "com.example.shared", "com.example.shared",
            ])
    }

    func testExactPublicationLookupRetainsDuplicateBundleRecords() {
        let feed = URL(string: "https://duplicates.example/feed.json")!
        let first = StoreApp(
            bundleIdentifier: "com.example.duplicate", name: "First publication",
            versions: [
                AppVersion(
                    versionString: "4.0",
                    links: [
                        AppDownloadLink(url: URL(string: "https://cdn.example/first.ipa")!)
                    ])
            ])
        let second = StoreApp(
            bundleIdentifier: "com.example.duplicate", name: "Second publication",
            versions: [
                AppVersion(
                    versionString: "4.0",
                    links: [
                        AppDownloadLink(url: URL(string: "https://cdn.example/second.ipa")!)
                    ])
            ])
        let catalog = SourceCatalog(sources: [
            AppSource(id: feed, name: "Duplicate feed", apps: [first, second])
        ])

        let publications = catalog.publications(
            bundleIdentifier: "com.example.duplicate", versionString: "4.0")
        XCTAssertEqual(publications.count, 2)
        XCTAssertEqual(Set(publications.map(\.id)).count, 2)
        XCTAssertEqual(publications.map(\.app.name), ["First publication", "Second publication"])
        XCTAssertEqual(Set(publications.map(\.recordLabel)).count, 2)
    }

    func testVersionPublicationsExposeEveryExactFeedLinkWithStableIdentity() {
        let feedA = URL(string: "https://one.example/feed.json")!
        let feedB = URL(string: "https://two.example/feed.json")!
        let firstLink = AppDownloadLink(
            url: URL(string: "https://cdn.example/app.ipa?token=rotates")!,
            size: 120, checksum: String(repeating: "a", count: 64))
        let alternateLink = AppDownloadLink(
            url: URL(string: "https://mirror.example/app.ipa?sig=temporary")!,
            size: 140, checksum: String(repeating: "b", count: 64))
        let secondFeedLink = AppDownloadLink(
            url: URL(string: "https://other-cdn.example/app.ipa?token=second")!,
            size: 120, checksum: String(repeating: "a", count: 64))
        func app(_ links: [AppDownloadLink]) -> StoreApp {
            StoreApp(
                bundleIdentifier: "com.example.multifeed", name: "Multifeed",
                versions: [AppVersion(versionString: "3.1", links: links)])
        }
        let catalog = SourceCatalog(sources: [
            AppSource(id: feedA, name: "A", apps: [app([firstLink, alternateLink])]),
            AppSource(id: feedB, name: "B", apps: [app([secondFeedLink])]),
        ])

        let publications = catalog.publications(
            bundleIdentifier: "com.example.multifeed", versionString: "3.1")
        XCTAssertEqual(publications.count, 3)
        XCTAssertEqual(publications.map(\.source.id), [feedA, feedA, feedB])
        XCTAssertEqual(publications.map(\.link.url), [firstLink.url, alternateLink.url, secondFeedLink.url])
        XCTAssertEqual(publications[0].linkID, publications[2].linkID)
        XCTAssertNotEqual(publications[0].recordLabel, publications[1].recordLabel)
        XCTAssertNotEqual(publications[0].id, publications[2].id)
        XCTAssertFalse(publications.contains { $0.id.contains("rotates") || $0.id.contains("temporary") })
    }

    func testIndexedPublicationsPreserveTrackFilteringFeedOrderAndLinkDeduplication() {
        let feed = URL(string: "https://indexed.example/feed.json")!
        let stableURL = URL(string: "https://cdn.example/app.ipa?token=stable")!
        let rotatedURL = URL(string: "https://cdn.example/app.ipa?token=rotated")!
        let betaURL = URL(string: "https://beta.example/app.ipa")!
        let checksum = String(repeating: "a", count: 64)
        let stable = AppVersion(
            versionString: "5.0",
            links: [
                AppDownloadLink(url: stableURL, size: 80, checksum: checksum),
                AppDownloadLink(url: rotatedURL, size: 80, checksum: checksum),
                AppDownloadLink(url: URL(string: "https://cdn.example/app.ipa?token=no-checksum")!, size: 80),
            ], channel: nil)
        let beta = AppVersion(
            versionString: "5.0",
            links: [
                AppDownloadLink(url: betaURL, size: 90)
            ], channel: "beta")
        let unrelated = AppVersion(
            versionString: "4.9",
            links: [
                AppDownloadLink(url: URL(string: "https://cdn.example/old.ipa")!)
            ])
        let storeApp = StoreApp(
            bundleIdentifier: "com.example.indexed", name: "Indexed",
            versions: [stable, beta, unrelated])
        let otherApp = StoreApp(
            bundleIdentifier: "com.example.other", name: "Other",
            versions: [stable])
        let catalog = SourceCatalog(sources: [
            AppSource(id: feed, name: "Indexed", apps: [storeApp, otherApp])
        ])

        let allTracks = catalog.publications(
            bundleIdentifier: "com.example.indexed", versionString: "5.0")
        XCTAssertEqual(allTracks.map(\.version.channel), [nil, "beta"])
        XCTAssertEqual(allTracks.map(\.link.url), [stableURL, betaURL])
        XCTAssertEqual(
            catalog.publications(bundleIdentifier: "com.example.indexed", version: beta)
                .map(\.link.url),
            [betaURL])
        XCTAssertTrue(
            catalog.publications(
                bundleIdentifier: "com.example.missing", versionString: "5.0"
            ).isEmpty)
    }

    func testIndexedSearchMatchesAllFieldsAndPreservesAlphabeticalCategoryResults() {
        let source = AppSource(
            id: URL(string: "https://search.example/feed.json")!,
            name: "Search",
            apps: [
                app("com.example.zeta", name: "Zeta Player", developer: "North Studio", category: .utilities),
                app("com.example.alpha", name: "Alpha Reader", developer: "South Studio", category: .utilities),
                StoreApp(
                    bundleIdentifier: "org.example.beta", name: "Beta Tool",
                    subtitle: "Offline archive", developerName: "Archive Works",
                    category: .games, versions: []),
            ])
        let catalog = SourceCatalog(sources: [source])

        XCTAssertEqual(catalog.search("  ALPHA  ").map(\.app.bundleIdentifier), ["com.example.alpha"])
        XCTAssertEqual(catalog.search("offline").map(\.app.bundleIdentifier), ["org.example.beta"])
        XCTAssertEqual(catalog.search("north studio").map(\.app.bundleIdentifier), ["com.example.zeta"])
        XCTAssertEqual(catalog.search("COM.EXAMPLE.ZETA").map(\.app.bundleIdentifier), ["com.example.zeta"])
        XCTAssertEqual(catalog.search("archive works").map(\.app.bundleIdentifier), ["org.example.beta"])
        XCTAssertEqual(
            catalog.search("utilities").map(\.app.bundleIdentifier),
            [
                "com.example.alpha", "com.example.zeta",
            ])
        XCTAssertEqual(
            catalog.search("", category: .utilities).map(\.app.bundleIdentifier),
            [
                "com.example.alpha", "com.example.zeta",
            ])
        XCTAssertTrue(catalog.search("offline", category: .utilities).isEmpty)
    }
    func testCatalogSearchSuggestionsArePreindexedDeduplicatedAndBounded() {
        let source = AppSource(
            id: URL(string: "https://suggestion-index.example/feed.json")!,
            name: "Suggestions",
            apps: [
                StoreApp(
                    bundleIdentifier: "org.example.nova", name: "Nova Notes",
                    developerName: "North Studio", versions: []),
                StoreApp(
                    bundleIdentifier: "org.example.north", name: "Northwind",
                    developerName: "North Studio", versions: []),
                StoreApp(
                    bundleIdentifier: "org.example.nova.alt", name: "Nova Notes",
                    developerName: "Northstar Labs", versions: []),
            ])
        let catalog = SourceCatalog(sources: [source])

        XCTAssertEqual(
            catalog.searchSuggestions(matching: "no", limit: 5),
            ["Northwind", "North Studio", "Nova Notes", "Northstar Labs"])
        XCTAssertEqual(
            catalog.searchSuggestions(matching: "nor", limit: 1),
            ["Northwind"])
        XCTAssertEqual(
            catalog.searchSuggestions(matching: "NOVA NOTES", limit: 5),
            [])
        XCTAssertTrue(catalog.searchSuggestions(matching: "  ", limit: 5).isEmpty)
        XCTAssertTrue(catalog.searchSuggestions(matching: "no", limit: 0).isEmpty)
        XCTAssertEqual(
            catalog.searchSuggestions(matching: "no", limit: 5, excluding: ["nova notes"]),
            ["Northwind", "North Studio", "Northstar Labs"])
    }

    func testCatalogFacetFiltersIntersectCategoryDeveloperAndReleaseTrack() {
        let source = AppSource(
            id: URL(string: "https://facets.example/feed.json")!,
            name: "Facets",
            apps: [
                StoreApp(
                    bundleIdentifier: "com.example.alpha", name: "Alpha",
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
                                AppDownloadLink(url: URL(string: "https://cdn.example/alpha-beta.ipa")!, platform: .simulator)
                            ], channel: "beta"),
                    ]),
                StoreApp(
                    bundleIdentifier: "com.example.beta", name: "Beta",
                    developerName: "South Studio", category: .utilities,
                    versions: [
                        AppVersion(
                            versionString: "1.0",
                            links: [
                                AppDownloadLink(url: URL(string: "https://cdn.example/beta.ipa")!)
                            ])
                    ]),
                StoreApp(
                    bundleIdentifier: "com.example.gamma", name: "Gamma",
                    developerName: "north studio", category: .games,
                    versions: [
                        AppVersion(
                            versionString: "1.0",
                            links: [
                                AppDownloadLink(url: URL(string: "https://cdn.example/gamma.ipa")!)
                            ])
                    ]),
                StoreApp(
                    bundleIdentifier: "com.example.delta", name: "Delta",
                    developerName: "South Studio", category: .utilities,
                    versions: [
                        AppVersion(
                            versionString: "1.0",
                            links: [
                                AppDownloadLink(url: URL(string: "https://cdn.example/delta.ipa")!)
                            ])
                    ]),
            ])
        let catalog = SourceCatalog(sources: [source])

        XCTAssertEqual(catalog.availableDevelopers, ["North Studio", "South Studio"])
        XCTAssertEqual(catalog.availableReleaseTracks, ["stable", "beta"])
        XCTAssertEqual(
            catalog.filteredEntries(category: .utilities, developer: " NORTH STUDIO ", releaseTrack: "stable")
                .map(\.app.bundleIdentifier),
            ["com.example.alpha"])
        XCTAssertEqual(
            catalog.filteredEntries(developer: "north studio", releaseTrack: "beta")
                .map(\.app.bundleIdentifier),
            ["com.example.alpha"])
        let alpha = catalog.entry(bundleIdentifier: "com.example.alpha")!
        XCTAssertEqual(catalog.releaseVersion(for: alpha, track: "beta")?.versionString, "2.0-beta")
        XCTAssertEqual(catalog.releaseVersion(for: alpha, track: "stable")?.versionString, "1.0")
        XCTAssertTrue(catalog.filteredEntries(developer: "Missing Studio").isEmpty)
    }

    func testRelatedEntriesRankPublisherThenCategoryWithoutSelfOrUnrelatedApps() {
        let source = AppSource(
            id: URL(string: "https://feed.example/apps.json")!,
            name: "Example",
            apps: [
                app("com.example.current", name: "Current", developer: "Studio", category: .games),
                app("com.example.publisher", name: "Publisher App", developer: " studio ", category: .other),
                app("com.example.same-category", name: "Same Category", developer: "Other", category: .games),
                app("com.example.unrelated", name: "Unrelated", developer: "Elsewhere", category: .other),
            ])
        let catalog = SourceCatalog(sources: [source])

        XCTAssertEqual(
            catalog.relatedEntries(for: source.apps[0]).map(\.app.bundleIdentifier),
            ["com.example.publisher", "com.example.same-category"])
        XCTAssertTrue(catalog.relatedEntries(for: source.apps[0], limit: 0).isEmpty)
    }

    func testFeedScreenshotsDecodeOnlyWebURLsAndDeduplicate() throws {
        let app = try JSONDecoder().decode(
            StoreApp.self,
            from: Data(
                """
                {
                  "bundleIdentifier":"com.example.screens",
                  "name":"Screens",
                  "screenshotURLs":[
                    "https://images.example/one.png",
                    {"url":"https://images.example/two.png"},
                    "https://images.example/one.png",
                    "file:///private/secret.png"
                  ],
                  "versions":[]
                }
                """.utf8))

        XCTAssertEqual(
            app.screenshots.map(\.absoluteString),
            [
                "https://images.example/one.png",
                "https://images.example/two.png",
            ])
    }

    func testFirstSourceOrderControlsDuplicateMetadataPriority() {
        let preferred = app("com.example.duplicate", name: "Preferred", featured: true)
        let fallback = app("com.example.duplicate", name: "Fallback", featured: false)
        let catalog = SourceCatalog(sources: [
            AppSource(id: URL(string: "https://first.example/feed.json")!, name: "First", apps: [preferred]),
            AppSource(id: URL(string: "https://second.example/feed.json")!, name: "Second", apps: [fallback]),
        ])

        let entry = catalog.entry(bundleIdentifier: "com.example.duplicate")
        XCTAssertEqual(entry?.app.name, "Preferred")
        XCTAssertEqual(
            entry?.sources,
            [
                URL(string: "https://first.example/feed.json")!,
                URL(string: "https://second.example/feed.json")!,
            ])
    }

    func testLocalCollectionsDeduplicateAndPersistStableIdentifiers() throws {
        var collection = StoreCollection(
            name: "  Essentials  ",
            bundleIdentifiers: ["com.example.one", "com.example.one", "  "])
        XCTAssertEqual(collection.name, "Essentials")
        XCTAssertEqual(collection.bundleIdentifiers, ["com.example.one"])
        XCTAssertTrue(collection.add(bundleIdentifier: "com.example.two"))
        XCTAssertFalse(collection.add(bundleIdentifier: "com.example.two"))
        XCTAssertFalse(collection.add(bundleIdentifier: "  "))
        XCTAssertTrue(collection.remove(bundleIdentifier: "com.example.one"))
        XCTAssertFalse(collection.remove(bundleIdentifier: "com.example.missing"))

        let encoded = try JSONEncoder().encode(collection)
        XCTAssertEqual(try JSONDecoder().decode(StoreCollection.self, from: encoded), collection)
        let id = UUID()
        let legacy = try JSONSerialization.data(withJSONObject: [
            "id": id.uuidString,
            "name": "  Restored  ",
            "bundleIdentifiers": ["com.example.one", "com.example.one", " "],
        ])
        let restored = try JSONDecoder().decode(StoreCollection.self, from: legacy)
        XCTAssertEqual(restored.name, "Restored")
        XCTAssertEqual(restored.bundleIdentifiers, ["com.example.one"])
    }

    private func app(
        _ identifier: String,
        name: String,
        featured: Bool = false,
        date: Date? = nil,
        developer: String? = nil,
        category: AppCategory = .utilities,
        icon: URL? = nil,
        screenshots: [URL] = []
    ) -> StoreApp {
        StoreApp(
            bundleIdentifier: identifier,
            name: name,
            developerName: developer,
            iconURL: icon,
            screenshots: screenshots,
            category: category,
            versions: [AppVersion(versionString: "1.0", date: date, links: [])],
            featured: featured)
    }
}
