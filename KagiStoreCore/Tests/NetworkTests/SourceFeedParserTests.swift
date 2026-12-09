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
          "apps": [{"name": "Reader", "bundleIdentifier": "org.example.reader", "version": "2.1", "downloadURL": "https://example.test/reader.ipa"}],
          "news": [{"title": "Reader updated", "appID": "org.example.reader", "date": "2026-12-01T10:00:00Z"}],
          "permissions": [{"name": "Camera", "description": "Camera access"}]
        }
        """
        let feed = try parser.parse(Data(json.utf8), sourceURL: try url("https://example.test/source.json"), sourceName: "Catalog")
        XCTAssertEqual(feed.apps.count, 1)
        XCTAssertEqual(feed.apps.first?.bundleIdentifier, "org.example.reader")
        XCTAssertEqual(feed.apps.first?.version, "2.1")
        XCTAssertEqual(feed.news.first?.title, "Reader updated")
        XCTAssertEqual(feed.permissions, ["Camera"])
    }

    func testParsesESignRepositoryShape() throws {
        let json = """
        {"apps":[{"name":"Signer","bundleID":"com.example.signer","versionString":"1.4","downloadUrl":"https://example.test/signer.ipa"}],"news":[]}
        """
        let feed = try parser.parse(Data(json.utf8), sourceURL: try url("https://example.test/esign.json"))
        XCTAssertEqual(feed.apps.first?.name, "Signer")
        XCTAssertEqual(feed.apps.first?.bundleIdentifier, "com.example.signer")
        XCTAssertEqual(feed.apps.first?.downloadURL?.absoluteString, "https://example.test/signer.ipa")
    }

    func testParsesGitHubReleasesAndBuildsDownloadListing() throws {
        let json = """
        [{"id":42,"name":"Sample App","tag_name":"v3.0","published_at":"2026-11-30T12:00:00Z","html_url":"https://github.com/acme/sample/releases/tag/v3.0","assets":[{"name":"Sample.ipa","browser_download_url":"https://github.com/acme/sample/releases/download/v3.0/Sample.ipa"}]}]
        """
        let feed = try parser.parse(Data(json.utf8), sourceURL: try url("https://github.com/acme/sample"))
        XCTAssertEqual(feed.apps.first?.version, "v3.0")
        XCTAssertEqual(feed.apps.first?.downloadURL?.lastPathComponent, "Sample.ipa")
        XCTAssertEqual(feed.news.first?.title, "Sample App")
        XCTAssertEqual(try parser.githubReleasesURL(for: url("https://github.com/acme/sample")).absoluteString, "https://api.github.com/repos/acme/sample/releases")
        XCTAssertEqual(try parser.githubReleasesURL(forRepository: "acme/sample").absoluteString, "https://api.github.com/repos/acme/sample/releases")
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
        XCTAssertEqual(reader?.apps.map(\.bundleIdentifier), ["org.example.reader", "ORG.EXAMPLE.READER"])
        XCTAssertEqual(reader?.sourceCount, 2)
        XCTAssertEqual(reader?.availabilityDescription, "available from 2 sources")
        XCTAssertEqual(groups.count, 2)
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
