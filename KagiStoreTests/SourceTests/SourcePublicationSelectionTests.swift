//
//  SourcePublicationSelectionTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

final class SourcePublicationSelectionTests: XCTestCase {
    func testAmbiguousPublicationsRequireExactChoiceAndStaleChoiceNeverFallsBack() throws {
        let firstFeed = URL(string: "https://first.example/feed.json")!
        let secondFeed = URL(string: "https://second.example/feed.json")!
        let candidates = publications(
            feeds: [firstFeed, secondFeed],
            links: [URL(string: "https://cdn.example/first.ipa")!])
        XCTAssertEqual(candidates.count, 2)
        XCTAssertNil(AppDetailsPublicationSelection.resolve(
            candidates, selectedPublicationID: nil, selectedSourceFeedURL: nil))

        let explicitlySelected = try XCTUnwrap(AppDetailsPublicationSelection.resolve(
            candidates,
            selectedPublicationID: candidates[1].id,
            selectedSourceFeedURL: candidates[1].source.id))
        XCTAssertEqual(explicitlySelected.id, candidates[1].id)

        let afterPublisherRemoval = [candidates[1]]
        XCTAssertNil(AppDetailsPublicationSelection.resolve(
            afterPublisherRemoval,
            selectedPublicationID: candidates[0].id,
            selectedSourceFeedURL: candidates[0].source.id),
            "a disappeared selection must not silently become another publisher")
    }

    func testSameFeedMultipleLinksNeedSelectionAndVersionOnlyAutoSelectsWhenUnique() throws {
        let feed = URL(string: "https://source.example/feed.json")!
        let candidates = publications(feeds: [feed], links: [
            URL(string: "https://cdn.example/a.ipa")!,
            URL(string: "https://cdn.example/b.ipa")!,
        ])
        XCTAssertNil(AppDetailsPublicationSelection.resolve(
            candidates, selectedPublicationID: nil, selectedSourceFeedURL: feed))

        let one = try XCTUnwrap(publications(
            feeds: [feed], links: [URL(string: "https://cdn.example/a.ipa")!]).first)
        XCTAssertEqual(AppDetailsPublicationSelection.resolve(
            [one], selectedPublicationID: nil, selectedSourceFeedURL: nil)?.id, one.id)
    }

    private func publications(feeds: [URL], links: [URL]) -> [SourceCatalog.Publication] {
        let app = StoreApp(
            bundleIdentifier: "org.example.reader",
            name: "Reader",
            versions: [AppVersion(
                versionString: "2.0",
                links: links.map { AppDownloadLink(url: $0) }
            )])
        let sources = feeds.map { feed in
            AppSource(id: feed, name: feed.host ?? "Feed", apps: [app])
        }
        return SourceCatalog(sources: sources).publications(
            bundleIdentifier: app.bundleIdentifier,
            versionString: "2.0")
    }
}
