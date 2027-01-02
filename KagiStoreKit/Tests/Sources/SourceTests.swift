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
                  "appID": "com.example.demo",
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
        XCTAssertEqual(source.news.first?.id, "news-1")
        XCTAssertEqual(source.news.first?.appIdentifier, "com.example.demo")
        let persistedNews = try JSONDecoder().decode(
            SourceNewsItem.self,
            from: JSONEncoder().encode(try XCTUnwrap(source.news.first)))
        XCTAssertEqual(persistedNews, source.news.first)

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

    func testMalformedAppEntryDoesNotDiscardValidAppsFromFeed() throws {
        let json = """
            {
              "name": "Mixed Feed",
              "apps": [
                {"bundleIdentifier":"com.example.valid","name":"Valid","versions":[]},
                {"name":"Broken","versions":"not-an-array"},
                {"bundleIdentifier":42,"name":"Wrong identifier type","versions":[]}
              ]
            }
            """
        let source = try parser.parse(
            Data(json.utf8),
            feedURL: URL(string: "https://mixed.example/feed.json")!)
        XCTAssertEqual(source.apps.map(\.bundleIdentifier), ["com.example.valid"])
    }

    func testFeaturedAppsListPromotesMatchingCatalogEntries() throws {
        let json = """
            {
              "name":"Featured Feed",
              "featuredApps":["com.example.featured"],
              "apps":[
                {"bundleIdentifier":"com.example.featured","name":"Featured","versions":[]},
                {"bundleIdentifier":"com.example.regular","name":"Regular","versions":[]}
              ]
            }
            """
        let source = try parser.parse(
            Data(json.utf8),
            feedURL: URL(string: "https://featured.example/feed.json")!)
        let catalog = SourceCatalog(sources: [source])

        XCTAssertEqual(catalog.featuredEntries().map(\.app.bundleIdentifier), ["com.example.featured"])
        XCTAssertNil(source.app(withBundleIdentifier: "com.example.regular")?.featured)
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
        XCTAssertEqual(
            source.apps.first?.screenshots.map(\.absoluteString),
            [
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

    func testAltStoreFlatMetadataAcceptsVersionDescriptionAndUnixDate() throws {
        let json = """
            {"apps":[{
              "id":"com.example.flatmeta",
              "name":"Flat metadata",
              "version":"1.0",
              "versionDate":1770000000,
              "versionDescription":"Flat release notes",
              "downloadURL":"https://cdn.example/flat.ipa"
            }]}
            """
        let source = try parser.parse(
            Data(json.utf8),
            feedURL: URL(string: "https://flat.example/feed.json")!)
        let version = try XCTUnwrap(source.apps.first?.latestVersion)

        XCTAssertEqual(version.localizedDescription, "Flat release notes")
        XCTAssertEqual(version.date, Date(timeIntervalSince1970: 1_770_000_000))
    }

    func testBariReleaseChannelsDecodeTrackMetadataAndStableBuilds() throws {
        let json = """
            {
              "name": "Tracked Feed",
              "apps": [{
                "bundleIdentifier": "com.example.tracks",
                "name": "Tracked App",
                "releaseChannels": [
                  {"track":"stable","releases":[{
                    "version":"2.0",
                    "date":"2026-03-01",
                    "localizedDescription":"Stable fixes",
                    "downloadURL":"https://cdn.example/stable.ipa",
                    "minOSVersion":"17.0"
                  },{
                    "version":"1.9",
                    "downloadURL":"https://cdn.example/stable-1.9.ipa"
                  }]},
                  {"track":" Beta ","releases":[{
                    "version":"2.1-beta.2",
                    "date":"2026-03-05",
                    "localizedDescription":"Preview features",
                    "downloadURL":"https://cdn.example/beta.ipa",
                    "minOSVersion":"17.2"
                  }]}
                ]
              }]
            }
            """
        let source = try parser.parse(
            Data(json.utf8),
            feedURL: URL(string: "https://tracked.example/feed.json")!)
        let app = try XCTUnwrap(source.apps.first)
        let stable = try XCTUnwrap(app.versions.first { $0.channel == nil })
        let beta = try XCTUnwrap(app.versions.first { $0.channel == "beta" })

        XCTAssertEqual(stable.versionString, "2.0")
        XCTAssertTrue(app.versions.contains { $0.versionString == "1.9" && $0.channel == nil })
        XCTAssertEqual(stable.minOSVersion, "17.0")
        XCTAssertEqual(stable.localizedDescription, "Stable fixes")
        XCTAssertEqual(stable.preferredLink?.url.absoluteString, "https://cdn.example/stable.ipa")
        XCTAssertEqual(beta.versionString, "2.1-beta.2")
        XCTAssertEqual(beta.minOSVersion, "17.2")
        XCTAssertEqual(beta.localizedDescription, "Preview features")
        XCTAssertEqual(app.latestVersion?.channel, "beta")

        let catalog = SourceCatalog(sources: [source])
        XCTAssertEqual(
            catalog.publications(bundleIdentifier: app.bundleIdentifier, version: stable).map(\.link.url),
            [try XCTUnwrap(stable.preferredLink?.url)])
        XCTAssertEqual(
            catalog.publications(bundleIdentifier: app.bundleIdentifier, version: beta).map(\.link.url),
            [try XCTUnwrap(beta.preferredLink?.url)])
    }

    func testSelectedReleaseChannelKeepsSameVersionPublicationsSeparate() throws {
        let stableURL = URL(string: "https://cdn.example/stable.ipa")!
        let betaURL = URL(string: "https://cdn.example/beta.ipa")!
        let stable = AppVersion(
            versionString: "2.0",
            links: [AppDownloadLink(url: stableURL)])
        let beta = AppVersion(
            versionString: "2.0",
            links: [AppDownloadLink(url: betaURL)],
            channel: "beta")
        let app = StoreApp(
            bundleIdentifier: "com.example.same-version-track",
            name: "Same version, separate tracks",
            versions: [beta, stable])
        let catalog = SourceCatalog(sources: [
            AppSource(
                id: URL(string: "https://tracks.example/feed.json")!,
                name: "Tracks",
                apps: [app])
        ])

        XCTAssertNil(app.latestVersion?.channel, "Stable wins a version-number tie for default actions.")
        let restoredBeta = try JSONDecoder().decode(
            AppVersion.self, from: JSONEncoder().encode(beta))
        XCTAssertEqual(restoredBeta, beta, "Track identity survives persistence round-trips.")
        XCTAssertEqual(
            catalog.publications(bundleIdentifier: app.bundleIdentifier, version: stable).map(\.link.url),
            [stableURL])
        XCTAssertEqual(
            catalog.publications(bundleIdentifier: app.bundleIdentifier, version: beta).map(\.link.url),
            [betaURL])
    }

    func testReleaseChannelDoesNotDuplicateFlatVersionWithSameDownload() throws {
        let json = """
            {"name":"Tracks","apps":[{
              "bundleIdentifier":"com.example.trackduplicate",
              "name":"Track duplicate",
              "version":"2.0-beta.1",
              "downloadURL":"https://cdn.example/beta.ipa",
              "releaseChannels":[{"track":"beta","releases":[{
                "version":"2.0-beta.1","downloadURL":"https://cdn.example/beta.ipa"
              }]}]
            }]}
            """
        let source = try parser.parse(
            Data(json.utf8),
            feedURL: URL(string: "https://tracks.example/feed.json")!)
        let versions = try XCTUnwrap(source.apps.first?.versions)

        XCTAssertEqual(versions.count, 1)
        XCTAssertEqual(versions.first?.channel, "beta")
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
        let settings = """
            {
              "schemaVersion": 1,
              "sources": [
                {"url":"https://one.test/feed.json","isEnabled":false,"isFavorite":true,"sortOrder":4},
                {"url":"http://insecure.test/f","displayName":"Insecure"}
              ]
            }
            """
        let settingsResult = try SourceListCodec.importList(settings, format: .json)
        XCTAssertEqual(
            settingsResult.urls,
            [
                URL(string: "https://one.test/feed.json")!,
                URL(string: "http://insecure.test/f")!,
            ])
        XCTAssertEqual(
            settingsResult.settingsByURL[URL(string: "https://one.test/feed.json")!],
            SourceListCodec.PortableSourceSettings(
                displayName: nil, isEnabled: false, isFavorite: true, sortOrder: 4))

        // Legacy URL arrays remain supported, rejecting non-HTTP(S) entries.
        let array = """
            ["https://one.test/feed.json", "ftp://nope.test/f"]
            """
        let result = try SourceListCodec.importList(array, format: .json)
        XCTAssertEqual(result.urls, [URL(string: "https://one.test/feed.json")!])
        XCTAssertEqual(result.rejected, ["ftp://nope.test/f"])
    }

    func testPortableSourceSettingsExportImportPreservesDisabledFavoritesAndOrder() throws {
        let firstURL = URL(string: "https://one.test/feed.json")!
        let secondURL = URL(string: "https://two.test/feed.json")!
        let records = [
            SourceRecord(
                feedURL: firstURL, displayName: "Pinned Feed",
                isEnabled: false, sortOrder: 1, isFavorite: true, showsNews: false),
            SourceRecord(
                feedURL: secondURL, displayName: "Enabled Feed",
                isEnabled: true, sortOrder: 0, isFavorite: false, showsNews: true),
        ]
        let exported = try SourceListCodec.exportSettings(records)
        XCTAssertEqual(SourceListCodec.detectFormat(exported), .json)
        let imported = try SourceListCodec.importList(exported, format: .json)

        XCTAssertEqual(imported.urls.count, 2)
        XCTAssertEqual(
            imported.settingsByURL[firstURL],
            SourceListCodec.PortableSourceSettings(
                displayName: "Pinned Feed", isEnabled: false,
                isFavorite: true, showsNews: false, sortOrder: 1))
        XCTAssertEqual(
            imported.settingsByURL[secondURL],
            SourceListCodec.PortableSourceSettings(
                displayName: "Enabled Feed", isEnabled: true,
                isFavorite: false, showsNews: true, sortOrder: 0))
    }

    func testSourceRecordNewsPreferenceRoundTripsAndLegacyDefaultsOn() throws {
        let feed = URL(string: "https://news.example/feed.json")!
        var record = SourceRecord(feedURL: feed)
        record.showsNews = false
        let encoded = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(SourceRecord.self, from: encoded)
        XCTAssertFalse(decoded.showsNews)

        let legacy = Data(#"{"feedURL":"https://news.example/feed.json","displayName":"News","isEnabled":true,"sortOrder":0}"#.utf8)
        let migrated = try JSONDecoder().decode(SourceRecord.self, from: legacy)
        XCTAssertTrue(migrated.showsNews, "older source records keep their news enabled")
    }

    func testPortableSettingsRejectUnknownSchemaVersion() {
        let json = #"{"schemaVersion":2,"sources":[{"url":"https://one.test/feed.json"}]}"#
        XCTAssertThrowsError(try SourceListCodec.importList(json, format: .json)) { error in
            guard case SourceListCodec.ListError.unsupportedSchemaVersion = error else {
                return XCTFail("expected unsupportedSchemaVersion, got \(error)")
            }
        }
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

    func testImportsPublishedAltSourceObfuscatedAndDelimitedShares() throws {
        // Generated using the pinned AltSourceKit public share key format.
        let obfuscated = "source[5GHxhb1U7LczkY9gsTYKeNS0eg5D1LEPTrbwg3Of0OJxMQSdBGt9pCr6Ny0y4LqxOog6opDbmcSHOgg=]"
        let decoded = try SourceListCodec.importList(obfuscated, format: .text)
        XCTAssertEqual(
            decoded.urls,
            [
                URL(string: "https://one.example/feed.json")!,
                URL(string: "https://two.example/feed.json")!,
            ])

        let delimited = "aHR0cHM6Ly9vbmUuZXhhbXBsZS9mZWVkLmpzb25bSyRdaHR0cHM6Ly90d28uZXhhbXBsZS9mZWVkLmpzb24="
        let decodedDelimited = try SourceListCodec.importList(delimited, format: .text)
        XCTAssertEqual(decodedDelimited.urls, decoded.urls)
    }

    func testEncryptedSourceCodecRejectsOversizedShareBeforeDecoding() {
        let oversized = String(repeating: "A", count: EncryptedSourceCodec.maximumShareBytes + 1)
        XCTAssertFalse(EncryptedSourceCodec.looksLikeShare(oversized))
        XCTAssertNil(EncryptedSourceCodec.shareStrings(oversized))
    }

    func testImportBoundsDocumentSizeAndNetworkRequests() {
        let oversized = String(repeating: "x", count: SourceListCodec.maximumDocumentBytes + 1)
        XCTAssertThrowsError(try SourceListCodec.importList(oversized, format: .text)) { error in
            guard case SourceListCodec.ListError.documentTooLarge = error else {
                return XCTFail("expected documentTooLarge, got \(error)")
            }
        }
        let maximum = (0..<SourceListCodec.maximumEntries).map {
            "https://source\($0).example/feed.json"
        }.joined(separator: "\n")
        XCTAssertEqual(
            try SourceListCodec.importList(maximum, format: .text).urls.count,
            SourceListCodec.maximumEntries)

        let tooMany = (0...SourceListCodec.maximumEntries).map {
            "https://source\($0).example/feed.json"
        }.joined(separator: "\n")
        XCTAssertThrowsError(try SourceListCodec.importList(tooMany, format: .text)) { error in
            guard case SourceListCodec.ListError.tooManyEntries = error else {
                return XCTFail("expected tooManyEntries, got \(error)")
            }
        }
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
