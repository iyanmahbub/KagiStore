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

    func testClipboardIPAMatcherIgnoresQueryFragmentAndRequiresIPAPathSuffix() throws {
        let match = try XCTUnwrap(
            ClipboardIPAURLMatcher.match("https://downloads.example/Build.IPA?signature=abc#section")
        )

        XCTAssertEqual(match.url.absoluteString, "https://downloads.example/Build.IPA?signature=abc#section")
        XCTAssertEqual(match.deduplicationKey, "https://downloads.example/Build.IPA")
        XCTAssertNil(ClipboardIPAURLMatcher.match("https://downloads.example/Build.ipa.zip?file=latest.ipa"))
        XCTAssertNil(ClipboardIPAURLMatcher.match("http://downloads.example/Build.ipa"))
        XCTAssertNil(ClipboardIPAURLMatcher.match("not a URL"))
    }

    func testClipboardIPAPromptTrackerSuppressesTheSameURLAcrossTransientParameters() throws {
        var tracker = ClipboardIPAPromptTracker()
        let first = try XCTUnwrap(
            tracker.nextPromptURL(for: "https://downloads.example/Build.ipa?token=first#one")
        )

        XCTAssertEqual(first.absoluteString, "https://downloads.example/Build.ipa?token=first#one")
        XCTAssertNil(tracker.nextPromptURL(for: "https://downloads.example/Build.ipa?token=second#two"))
        XCTAssertNotNil(tracker.nextPromptURL(for: "https://downloads.example/Other.ipa"))
        XCTAssertNil(tracker.nextPromptURL(for: "https://downloads.example/Build.ipa?token=third#three"))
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
