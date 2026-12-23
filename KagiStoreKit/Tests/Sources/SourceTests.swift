//
//  SourceTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class SourceTests: XCTestCase {
    private let parser = SourceManifestParser()

    // MARK: - Manifest parsing

    func testParseStandardManifest() throws {
        let json = """
            {
              "name": "Example Feed",
              "subtitle": "Demo apps",
              "iconURL": "https://example.com/icon.png",
              "news": [
                {
                  "title": "Version 2 is out",
                  "identifier": "news-1",
                  "caption": "Faster downloads.",
                  "date": "2026-01-02T03:04:05Z",
                  "url": "https://example.com/news/1"
                }
              ],
              "apps": [
                {
                  "name": "Demo",
                  "bundleIdentifier": "com.example.demo",
                  "developerName": "Example Corp",
                  "subtitle": "A demo",
                  "description": "Does demos.",
                  "iconURL": "https://example.com/demo.png",
                  "category": "utilities",
                  "version": "1.2.0",
                  "versionDate": "2026-01-01",
                  "downloadURL": "https://example.com/demo.ipa",
                  "size": 12345,
                  "sha256": "ab25",
                  "versions": [
                    {
                      "version": "1.3.0",
                      "date": "2026-02-01",
                      "downloadURL": "https://example.com/demo-13.ipa",
                      "size": 999,
                      "minOSVersion": "15.0"
                    }
                  ]
                }
              ]
            }
            """
        let feedURL = URL(string: "https://example.com/src.json")!
        let source = try parser.parse(Data(json.utf8), feedURL: feedURL)
        XCTAssertEqual(source.name, "Example Feed")
        XCTAssertEqual(source.id, feedURL, "the fetch URL is the identity")
        XCTAssertEqual(source.news.count, 1)
        XCTAssertEqual(source.news.first?.title, "Version 2 is out")

        let app = try XCTUnwrap(source.apps.first)
        XCTAssertEqual(app.bundleIdentifier, "com.example.demo")
        XCTAssertEqual(app.category, .utilities)
        XCTAssertEqual(
            app.latestVersion?.versionString, "1.3.0",
            "explicit versions list wins over the flat version")
        XCTAssertEqual(
            app.latestVersion?.preferredLink?.url.absoluteString,
            "https://example.com/demo-13.ipa")
        XCTAssertEqual(app.latestVersion?.minOSVersion, "15.0")
    }

    func testAlternateSourceDialectRetainsPublishedScreenshots() throws {
        let json = """
        {"apps":[{
          "name":"Alternate",
          "bundleIdentifier":"com.example.alternate",
          "version":"1.0",
          "download":"https://example.com/app.ipa",
          "screenshots":[
            "https://images.example/one.png",
            {"imageURL":"https://images.example/two.png"},
            "file:///private/hidden.png"
          ]
        }]}
        """
        let source = try XCTUnwrap(
            AlternateSourceParser().parse(
                Data(json.utf8),
                feedURL: URL(string: "https://example.com/feed.json")!))
        XCTAssertEqual(source.apps.first?.screenshots.map(\.absoluteString), [
            "https://images.example/one.png",
            "https://images.example/two.png",
        ])
    }

    func testParseCompactIdentifiersAndFlatVersion() throws {
        let json = """
            {"name":"Mini","apps":[{"id":"com.mini.app","name":"Mini",
              "downloadURL":"https://example.com/mini.ipa","version":"1.0"}]}
            """
        let source = try parser.parse(
            Data(json.utf8),
            feedURL: URL(string: "https://x.test/feed")!)
        let app = try XCTUnwrap(source.apps.first)
        XCTAssertEqual(app.bundleIdentifier, "com.mini.app")
        XCTAssertEqual(app.latestVersion?.versionString, "1.0")
        XCTAssertEqual(
            app.latestVersion?.preferredLink?.url.absoluteString,
            "https://example.com/mini.ipa")
    }

    func testFeedIdentityOverridesDeclaredId() throws {
        let json = """
            {"id":"https://stale.test/old","name":"Stale","apps":[]}
            """
        let feedURL = URL(string: "https://fresh.test/new")!
        let source = try parser.parse(Data(json.utf8), feedURL: feedURL)
        XCTAssertEqual(source.id, feedURL)
    }

    func testParseRejectsMissingApps() {
        // No top-level `id` and no way to anchor an object document means
        // the identity check inside AppSource fails first.
        XCTAssertThrowsError(
            try parser.parse(
                Data("not json".utf8),
                feedURL: URL(string: "https://x.test/f")!))
        XCTAssertThrowsError(
            try parser.parse(
                Data("{\"name\":5}".utf8),
                feedURL: URL(string: "https://x.test/f")!))
    }

    func testPlainJSONURLListBecomesEmptyCatalog() throws {
        let json = """
            ["https://a.test/feed.json", "https://b.test/feed.json"]
            """
        let feedURL = URL(string: "https://c.test/list")!
        let source = try parser.parse(Data(json.utf8), feedURL: feedURL)
        XCTAssertEqual(source.id, feedURL)
        XCTAssertTrue(source.apps.isEmpty)
        XCTAssertEqual(source.name, "c.test")
    }

    // MARK: - Source catalog

    func testCatalogMergeAndDedupe() throws {
        let a = AppSource(id: URL(string: "https://a.test/s")!, name: "A")
        let b = AppSource(id: URL(string: "https://b.test/s")!, name: "B")

        let shared = StoreApp(
            bundleIdentifier: "com.shared.app", name: "Shared",
            versions: [
                AppVersion(
                    versionString: "1.0",
                    links: [AppDownloadLink(url: URL(string: "https://b/1")!, size: 5)])
            ])
        var aNewer = StoreApp(
            bundleIdentifier: "com.shared.app", name: "Shared",
            versions: [
                AppVersion(
                    versionString: "2.0", date: Date(),
                    links: [AppDownloadLink(url: URL(string: "https://a/2")!, size: 10)]),
                AppVersion(
                    versionString: "1.0",
                    links: [AppDownloadLink(url: URL(string: "https://a/1")!, size: 5)]),
            ])

        let catalog = SourceCatalog(sources: [
            AppSource(id: a.id, name: "A", apps: [aNewer]),
            AppSource(id: b.id, name: "B", apps: [shared]),
            AppSource(id: a.id, name: "A", apps: [shared]),
        ])
        _ = aNewer

        XCTAssertEqual(catalog.entries.count, 2)
        let merged = try XCTUnwrap(catalog.entry(bundleIdentifier: "com.shared.app"))
        XCTAssertEqual(merged.sources.count, 2, "one URL per publishing feed")
        XCTAssertEqual(
            merged.newestVersion?.versionString, "2.0",
            "versions union across sources, newest wins")
        XCTAssertEqual(merged.app.versions.count, 2, "1.0 deduplicated, 2.0 added")

        let search = catalog.search("shared")
        XCTAssertEqual(search.count, 1)
        XCTAssertTrue(catalog.search("zzz").isEmpty)
    }

    func testCatalogBuilderActorMergesDuplicateBundleIdentifiers() async throws {
        let firstURL = URL(string: "https://builder.test/first")!
        let secondURL = URL(string: "https://builder.test/second")!
        let appA = StoreApp(
            bundleIdentifier: "com.builder.shared",
            name: "Shared",
            versions: [])
        let appB = StoreApp(
            bundleIdentifier: "com.builder.shared",
            name: "Shared",
            versions: [])
        let catalog = await SourceCatalogBuilder.shared.build(sources: [
            AppSource(id: firstURL, name: "First", apps: [appA]),
            AppSource(id: secondURL, name: "Second", apps: [appB]),
        ])

        let merged = try XCTUnwrap(catalog.entry(bundleIdentifier: "com.builder.shared"))
        XCTAssertEqual(catalog.entries.count, 1)
        XCTAssertEqual(merged.sources.count, 2)
    }

    func testCatalogPrecomputesAlphabeticalCategorySlices() {
        let source = AppSource(
            id: URL(string: "https://catalog.test/feed")!,
            name: "Catalog",
            apps: [
                StoreApp(
                    bundleIdentifier: "com.games.zulu",
                    name: "Zulu",
                    category: .games,
                    versions: []),
                StoreApp(
                    bundleIdentifier: "com.tools.alpha",
                    name: "Alpha",
                    category: .utilities,
                    versions: []),
                StoreApp(
                    bundleIdentifier: "com.games.beta",
                    name: "Beta",
                    category: .games,
                    versions: []),
            ])
        let catalog = SourceCatalog(sources: [source])

        XCTAssertEqual(catalog.availableCategories, [.games, .utilities])
        XCTAssertEqual(catalog.entries(category: .games).map(\.app.name), ["Beta", "Zulu"])
        XCTAssertEqual(catalog.search("beta", category: .games).map(\.app.name), ["Beta"])
        XCTAssertTrue(catalog.search("alpha", category: .games).isEmpty)
    }

    func testCatalogAppCountAndPublishers() {
        let source = AppSource(
            id: URL(string: "https://a.test/s")!, name: "A",
            apps: [
                StoreApp(bundleIdentifier: "com.one", name: "One", versions: []),
                StoreApp(bundleIdentifier: "com.two", name: "Two", versions: []),
            ])
        let catalog = SourceCatalog(sources: [source])
        XCTAssertEqual(catalog.appCount, 2)
        XCTAssertEqual(catalog.sources(publishing: "com.one").map(\.id), [source.id])
        XCTAssertTrue(catalog.sources(publishing: "com.missing").isEmpty)
    }

    // MARK: - Source list codec

    func testImportTextList() throws {
        let text = """
            # my sources
            https://one.test/feed.json
            https://two.test/feed.json
            https://one.test/feed.json
            """
        let result = try SourceListCodec.importList(text, format: .text)
        XCTAssertEqual(result.urls.count, 2, "duplicates collapse")
        XCTAssertEqual(result.duplicatesRemoved, 1)
        XCTAssertEqual(result.rejected.count, 1, "the comment line is rejected")
    }

    func testImportJSONList() throws {
        let json = """
            {"sources": ["https://one.test/feed.json", "http://insecure.test/f"]}
            """
        // An object without a top-level array is rejected as malformed…
        XCTAssertThrowsError(try SourceListCodec.importList(json, format: .json))

        // …while a real array imports cleanly, keeping only http(s) entries.
        let array = """
            ["https://one.test/feed.json", "ftp://nope.test/f"]
            """
        let result = try SourceListCodec.importList(array, format: .json)
        XCTAssertEqual(result.urls, [URL(string: "https://one.test/feed.json")!])
        XCTAssertEqual(result.rejected, ["ftp://nope.test/f"])
    }

    func testExportImportRoundTrip() throws {
        let urls = [URL(string: "https://a.test/1")!, URL(string: "https://b.test/2")!]
        for format in [SourceListCodec.Format.text, .json] {
            let exported = try SourceListCodec.exportList(urls, format: format)
            let reimported = try SourceListCodec.importList(exported, format: format)
            XCTAssertEqual(reimported.urls, urls, "\(format)")
        }
        XCTAssertEqual(SourceListCodec.detectFormat("[\"https://a.test/x\"]"), .json)
        XCTAssertEqual(SourceListCodec.detectFormat("https://a.test/x"), .text)
    }

    func testImportRejectsGarbage() {
        XCTAssertThrowsError(try SourceListCodec.importList("", format: .text)) { error in
            guard case SourceListCodec.ListError.emptyDocument = error else {
                return XCTFail("expected emptyDocument, got \(error)")
            }
        }
        XCTAssertThrowsError(try SourceListCodec.importList("not-a-url", format: .text)) { error in
            guard case SourceListCodec.ListError.noValidEntries = error else {
                return XCTFail("expected noValidEntries, got \(error)")
            }
        }
    }

    // MARK: - Feed safety (feed-check topics)

    func testHTMLInsteadOfJSONThrowsTypedDecodingError() {
        let html = Data("<html><body>rate limited</body></html>".utf8)
        XCTAssertThrowsError(try parser.parse(html)) { error in
            guard case StoreError.decodingFailed = error else {
                return XCTFail("expected decodingFailed, got \(error)")
            }
        }
    }

    func testAppWithoutAnyDownloadParsesAndStaysUninstallable() throws {
        let json = """
            {"name":"Bare","apps":[{"bundleIdentifier":"com.bare.app",
            "name":"Bare"}]}
            """
        let source = try parser.parse(
            Data(json.utf8),
            feedURL: URL(string: "https://b.test/f")!)
        let app = try XCTUnwrap(source.apps.first)
        XCTAssertNil(
            app.latestVersion,
            "an entry without a build parses but offers nothing to install")
    }

    func testEmptyAppsArrayIsValidButYieldsNoCatalog() throws {
        let json = #"{"name":"Empty","apps":[]}"#
        let source = try parser.parse(
            Data(json.utf8),
            feedURL: URL(string: "https://e.test/f")!)
        XCTAssertTrue(source.apps.isEmpty)
    }
}
