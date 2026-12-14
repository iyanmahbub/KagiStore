// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStoreNetwork

final class SearchIntentResolverTests: XCTestCase {
    private let resolver = SearchIntentResolver()

    func testClassifiesDirectPackageURL() {
        let result = resolver.resolve("https://downloads.example.test/builds/sample.ipa")
        guard case .package(let url, let fileExtension) = result else {
            return XCTFail("Expected a direct package intent.")
        }
        XCTAssertEqual(url.lastPathComponent, "sample.ipa")
        XCTAssertEqual(fileExtension, "ipa")
    }

    func testClassifiesRepositoryFeedURL() {
        let result = resolver.resolve("https://feeds.example.test/catalog.json")
        guard case .repositoryFeed(let url) = result else {
            return XCTFail("Expected a repository feed intent.")
        }
        XCTAssertEqual(url.pathExtension, "json")
    }

    func testClassifiesAppStoreURLAndExtractsNumericID() {
        let url = URL(string: "https://apps.apple.com/us/app/sample-tool/id123456789")
        let result = resolver.resolve(url?.absoluteString ?? "")
        guard case .appStore(_, let appID, let slug) = result else {
            return XCTFail("Expected an App Store intent.")
        }
        XCTAssertEqual(appID, "123456789")
        XCTAssertEqual(slug, "sample-tool")
    }

    func testClassifiesBareAndWebRepositoryReleaseCoordinates() {
        let bare = resolver.resolve("sample-owner/sample-repository")
        let web = resolver.resolve("https://github.com/sample-owner/sample-repository/releases/latest")
        guard case .release(let bareOwner, let bareRepository) = bare,
              case .release(let webOwner, let webRepository) = web else {
            return XCTFail("Expected release lookup intents.")
        }
        XCTAssertEqual(bareOwner, "sample-owner")
        XCTAssertEqual(bareRepository, "sample-repository")
        XCTAssertEqual(webOwner, bareOwner)
        XCTAssertEqual(webRepository, bareRepository)
    }
}
