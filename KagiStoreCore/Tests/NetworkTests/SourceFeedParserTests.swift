// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage
import XCTest
@testable import KagiStoreNetwork

final class SourceFeedParserTests: XCTestCase {
    private let parser = SourceFeedParser()

    private func url(_ value: String) throws -> URL { try XCTUnwrap(URL(string: value)) }

    func testParsesAltStoreAppsNewsAndPermissions() throws {
        let json = """
        {
          "name": "Catalog",
          "apps": [{
            "name": "Reader",
            "bundleIdentifier": "org.example.reader",
            "version": "2.1",
            "buildNumber": "42",
            "downloadURL": "https://example.test/reader.ipa"
          }],
          "news": [{"title": "Reader updated", "appID": "org.example.reader", "date": "2026-12-01T10:00:00Z"}],
          "permissions": [{"name": "Camera", "description": "Camera access"}]
        }
        """
        let feed = try parser.parse(
            Data(json.utf8),
            sourceURL: try url("https://example.test/source.json"),
            sourceName: "Catalog"
        )
        XCTAssertEqual(feed.apps.count, 1)
        XCTAssertEqual(feed.apps.first?.bundleIdentifier, "org.example.reader")
        XCTAssertEqual(feed.apps.first?.version, "2.1")
        XCTAssertEqual(feed.apps.first?.buildNumber, "42")
        XCTAssertEqual(feed.news.first?.title, "Reader updated")
        XCTAssertEqual(feed.permissions, ["Camera"])
    }

    func testExpandsVersionArraysAndReadsFeedUserInfo() throws {
        let json = """
        {
          "userInfo": {"name": "Community Catalog"},
          "apps": [{
            "name": "Reader",
            "bundleIdentifier": "org.example.reader",
            "category": "Books",
            "versions": [
              {"version": "2.0", "downloadURL": "https://feed.example/reader-2.ipa"},
              {"version": "1.0", "downloadURL": "https://feed.example/reader-1.ipa"}
            ]
          }]
        }
        """
        let feed = try parser.parse(
            Data(json.utf8),
            sourceURL: try url("https://feed.example/catalog.json")
        )

        XCTAssertEqual(feed.source.name, "Community Catalog")
        XCTAssertEqual(feed.apps.map(\.version), ["2.0", "1.0"])
        XCTAssertEqual(
            feed.apps.map { $0.downloadURL?.lastPathComponent },
            ["reader-2.ipa", "reader-1.ipa"]
        )
        XCTAssertTrue(feed.apps.allSatisfy { $0.category == "Books" })
    }

    func testGitHubReleaseUsesWildcardAssetPatternAndConfiguredBundleIdentifier() throws {
        let json = """
        [{"id":44,"name":"Reader 2.1","tag_name":"v2.1","assets":[
          {"id":91,"name":"reader-2.1.ipa","browser_download_url":"https://downloads.example/reader-2.1.ipa","size":100},
          {"id":92,"name":"reader-2.1-symbols.zip","browser_download_url":"https://downloads.example/symbols.zip","size":200}
        ]}]
        """
        let feed = try parser.parse(
            Data(json.utf8),
            sourceURL: try url("https://github.com/acme/reader"),
            githubAssetPattern: "reader-*.ipa",
            githubBundleIdentifier: "com.acme.reader"
        )
        XCTAssertEqual(feed.apps.count, 1)
        XCTAssertEqual(feed.apps.first?.bundleIdentifier, "com.acme.reader")
        XCTAssertEqual(feed.apps.first?.downloadURL?.lastPathComponent, "reader-2.1.ipa")
        XCTAssertEqual(feed.apps.first?.updateIdentifier, "release:44:asset:91")
    }

    func testGitHubReleaseWithoutIPAAssetIsNotAnAppListing() throws {
        let json = """
        [{"id":8,"name":"Source archive","tag_name":"v1.0","assets":[
          {"name":"Source.zip","browser_download_url":"https://feed.example/source.zip"}
        ]}]
        """
        let feed = try parser.parse(
            Data(json.utf8),
            sourceURL: try url("https://github.com/example/project")
        )

        XCTAssertTrue(feed.apps.isEmpty)
        XCTAssertEqual(feed.news.count, 1)
    }

    func testParsesESignRepositoryShape() throws {
        let json = """
        {
          "apps": [{
            "name": "Signer",
            "bundleID": "com.example.signer",
            "versionString": "1.4",
            "downloadUrl": "https://example.test/signer.ipa"
          }],
          "news": []
        }
        """
        let feed = try parser.parse(Data(json.utf8), sourceURL: try url("https://example.test/esign.json"))
        XCTAssertEqual(feed.apps.first?.name, "Signer")
        XCTAssertEqual(feed.apps.first?.bundleIdentifier, "com.example.signer")
        XCTAssertEqual(feed.apps.first?.downloadURL?.absoluteString, "https://example.test/signer.ipa")
    }

    func testParsesGitHubReleasesAndBuildsDownloadListing() throws {
        let json = """
        [{
          "id": 42,
          "name": "Sample App",
          "tag_name": "v3.0",
          "published_at": "2026-11-30T12:00:00Z",
          "html_url": "https://github.com/acme/sample/releases/tag/v3.0",
          "assets": [{
            "name": "Sample.ipa",
            "browser_download_url": "https://github.com/acme/sample/releases/download/v3.0/Sample.ipa"
          }]
        }]
        """
        let feed = try parser.parse(Data(json.utf8), sourceURL: try url("https://github.com/acme/sample"))
        XCTAssertEqual(feed.apps.first?.version, "v3.0")
        XCTAssertEqual(feed.apps.first?.downloadURL?.lastPathComponent, "Sample.ipa")
        XCTAssertEqual(feed.news.first?.title, "Sample App")
        XCTAssertEqual(feed.news.first?.appBundleIdentifier, "github.sample-app")
        let releasesURL = try parser.githubReleasesURL(for: url("https://github.com/acme/sample"))
        let conciseURL = try parser.githubReleasesURL(forRepository: "acme/sample")
        XCTAssertEqual(releasesURL.absoluteString, "https://api.github.com/repos/acme/sample/releases")
        XCTAssertEqual(conciseURL.absoluteString, "https://api.github.com/repos/acme/sample/releases")
    }

    func testGroupsBundleIdentifiersCaseInsensitivelyAcrossSources() {
        let firstSource = UUID()
        let secondSource = UUID()
        let apps = [
            AppPackage(name: "Reader", bundleIdentifier: "org.example.reader", version: "1.0", sourceID: firstSource),
            AppPackage(
                name: "Reader Plus",
                bundleIdentifier: "ORG.EXAMPLE.READER",
                version: "2.0",
                sourceID: secondSource
            ),
            AppPackage(name: "Clock", bundleIdentifier: "org.example.clock", version: "1.0", sourceID: firstSource)
        ]
        let groups = parser.groupAppsByBundleID(apps)
        let reader = groups.first { $0.bundleIdentifier == "org.example.reader" }
        XCTAssertEqual(reader?.apps.count, 2)
        XCTAssertEqual(reader?.apps.map(\.bundleIdentifier), ["ORG.EXAMPLE.READER", "org.example.reader"])
        XCTAssertEqual(reader?.sourceCount, 2)
        XCTAssertEqual(reader?.availabilityDescription, "Available from 2 sources")
        XCTAssertEqual(reader?.requiresSourceSelection, true)
        XCTAssertEqual(groups.count, 2)
    }

    func testMultiSourceCatalogDefaultsToHighestSemanticVersionAndKeepsDistinctIdentifiers() {
        let firstSource = UUID()
        let secondSource = UUID()
        let thirdSource = UUID()
        let packages = [
            AppPackage(
                name: "Reader 2",
                bundleIdentifier: "org.example.reader",
                version: "2.0.0",
                sourceID: firstSource
            ),
            AppPackage(
                name: "Reader 10",
                bundleIdentifier: "ORG.EXAMPLE.READER",
                version: "10.0.0",
                sourceID: secondSource
            ),
            AppPackage(
                name: "Clock",
                bundleIdentifier: "org.example.clock",
                version: "1.0.0",
                sourceID: thirdSource
            )
        ]

        let groups = parser.groupAppsByBundleID(packages)
        let reader = groups.first { $0.bundleIdentifier == "org.example.reader" }

        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(reader?.sourceCount, 2)
        XCTAssertTrue(reader?.requiresSourceSelection == true)
        XCTAssertEqual(reader?.apps.first?.name, "Reader 10")
        XCTAssertEqual(reader?.apps.first?.version, "10.0.0")
        XCTAssertEqual(reader?.apps.first?.sourceID, Optional(secondSource))
        XCTAssertFalse(groups.first { $0.bundleIdentifier == "org.example.clock" }?.requiresSourceSelection ?? true)
    }

    func testParsesStorefrontMetadataForProductDetails() throws {
        let json = """
        {
          "apps": [{
            "name": "Reader",
            "bundleIdentifier": "org.example.reader",
            "version": "2.0.0",
            "subtitle": "A quiet reading app",
            "developerName": "Example Studio",
            "developerURL": "https://example.test/developer",
            "description": "Read saved articles offline.",
            "releaseNotes": "Improved syncing.",
            "minimumOSVersion": "17.0",
            "sizeBytes": 52428800,
            "screenshots": ["https://example.test/shot.png"],
            "capabilities": ["Network", "Files"],
            "privacyURL": "https://example.test/privacy",
            "appStoreID": "123456789",
            "appStoreURL": "https://apps.apple.com/app/id123456789",
            "sha256": "aabbcc",
            "isTweaked": true,
            "freeAccountCompatible": true,
            "rating": 4.9,
            "category": "Utilities",
            "urlSchemes": ["reader", "readit"],
            "embeddedExtensionIdentifiers": ["org.example.reader.widget"]
          }],
          "news": [{
            "title": "Reader update",
            "appBundleIdentifiers": ["org.example.reader"],
            "url": "https://example.test/story"
          }]
        }
        """
        let feed = try parser.parse(Data(json.utf8), sourceURL: try url("https://example.test/feed.json"))
        let app = try XCTUnwrap(feed.apps.first)
        XCTAssertEqual(app.subtitle, "A quiet reading app")
        XCTAssertEqual(app.developerName, "Example Studio")
        XCTAssertEqual(app.minimumOSVersion, "17.0")
        XCTAssertEqual(app.fileSizeBytes, 52_428_800)
        XCTAssertEqual(app.screenshotURLs?.count, 1)
        XCTAssertEqual(app.capabilities, ["Network", "Files"])
        XCTAssertEqual(app.appStoreID, "123456789")
        XCTAssertTrue(app.isTweaked ?? false)
        XCTAssertTrue(app.isFreeAccountCompatible ?? false)
        XCTAssertEqual(app.rating, 4.9)
        XCTAssertEqual(app.category, "Utilities")
        XCTAssertEqual(app.urlSchemes, ["reader", "readit"])
        XCTAssertEqual(app.embeddedExtensionIdentifiers, ["org.example.reader.widget"])
        XCTAssertEqual(feed.news.first?.appBundleIdentifiers, ["org.example.reader"])
        XCTAssertEqual(feed.news.first?.url?.host, "example.test")
    }

    func testGroupsAppsWithHighestSemanticVersionFirst() {
        let bundle = "org.example.reader"
        let packages = [
            AppPackage(name: "Reader beta", bundleIdentifier: bundle, version: "v2.0.0-beta.1"),
            AppPackage(name: "Reader 1.9", bundleIdentifier: bundle, version: "1.9.0"),
            AppPackage(name: "Reader stable", bundleIdentifier: bundle, version: "2.0.0")
        ]
        let listing = parser.groupAppsByBundleID(packages).first
        XCTAssertEqual(listing?.apps.map(\.version), ["2.0.0", "v2.0.0-beta.1", "1.9.0"])
    }

    func testParsesJSON5CommentsUnquotedKeysAndSingleQuotedStrings() throws {
        let json5 = """
        {
          // Metadata comments are common in hand-maintained feeds.
          name: 'Community Catalog',
          apps: [{
            name: 'Reader',
            bundleIdentifier: 'org.example.reader',
            versions: [{
              version: '2.0.0',
              versionDate: '2026-12-01T10:00:00Z',
              downloadURL: 'https://feed.example/reader.ipa',
              localizedDescription: 'Read anywhere',
            }],
          }],
          news: [],
        }
        """
        let feed = try parser.parse(
            Data(json5.utf8),
            sourceURL: try url("https://feed.example/catalog.json5")
        )
        XCTAssertEqual(feed.source.name, "Community Catalog")
        XCTAssertEqual(feed.apps.first?.version, "2.0.0")
        XCTAssertEqual(feed.apps.first?.appDescription, "Read anywhere")
        XCTAssertEqual(feed.apps.first?.releaseDate, ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z"))
    }

    func testParsesVersionedLegacyMapAndCreatorSupportMetadata() throws {
        let json5 = """
        {
          apps: {
            'org.example.reader': {
              name: 'Reader',
              versions: [{
                version: '3.1',
                download_url: 'https://feed.example/reader.ipa',
                minOSVersion: '16.0',
                size: 1024,
                sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                patreonRequired: true,
                patreonURL: 'https://www.patreon.com/example',
              }],
            },
          },
        }
        """
        let feed = try parser.parse(
            Data(json5.utf8),
            sourceURL: try url("https://feed.example/legacy.json")
        )
        let app = try XCTUnwrap(feed.apps.first)
        XCTAssertEqual(app.bundleIdentifier, "org.example.reader")
        XCTAssertEqual(app.minimumOSVersion, "16.0")
        XCTAssertEqual(app.fileSizeBytes, 1_024)
        XCTAssertEqual(app.patreonURL?.host, "www.patreon.com")
        XCTAssertTrue(app.requiresPatreon == true)
    }

    func testNormalizesGitHubSourceURLsAndBareRepositoryIdentifiers() throws {
        let repositoryURL = try parser.normalizeSourceURL("Acme/Reader.git")
        let pageURL = try parser.normalizeSourceURL("HTTPS://GITHUB.COM/Acme/Reader/tree/main#readme")
        XCTAssertEqual(repositoryURL.absoluteString, "https://github.com/Acme/Reader")
        XCTAssertEqual(pageURL.absoluteString, "https://github.com/Acme/Reader")
        XCTAssertEqual(
            try parser.normalizeSourceURL("HTTP://Feed.Example.test/catalog.json/").absoluteString,
            "http://feed.example.test/catalog.json"
        )
    }
}
