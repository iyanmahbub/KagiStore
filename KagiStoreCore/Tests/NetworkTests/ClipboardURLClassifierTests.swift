// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import XCTest

final class ClipboardURLClassifierTests: XCTestCase {
    func testClassifiesArchiveAndRepositoryLinks() throws {
        let archive = try XCTUnwrap(ClipboardURLClassifier.classify("https://files.example/app.ipa"))
        let repository = try XCTUnwrap(ClipboardURLClassifier.classify("https://github.com/example/catalog"))
        let feed = try XCTUnwrap(ClipboardURLClassifier.classify("https://feeds.example/apps.json"))

        guard case .applicationArchive = archive else { return XCTFail("Expected an IPA archive") }
        guard case .repositoryFeed = repository else { return XCTFail("Expected a repository feed") }
        guard case .repositoryFeed = feed else { return XCTFail("Expected a repository feed") }
    }

    func testClassifiesAppStoreLinksAndRejectsArbitraryText() throws {
        let appStore = try XCTUnwrap(
            ClipboardURLClassifier.classify("https://apps.apple.com/app/example/id123")
        )
        XCTAssertNil(ClipboardURLClassifier.classify("not a URL or supported link"))
        XCTAssertNil(ClipboardURLClassifier.classify("http://files.example/app.ipa"))
        guard case .appStoreListing = appStore else { XCTFail("Expected an App Store listing"); return }
    }
}
