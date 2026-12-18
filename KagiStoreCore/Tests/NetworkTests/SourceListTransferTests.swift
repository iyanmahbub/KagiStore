// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStoreNetwork

final class SourceListTransferTests: XCTestCase {
    func testBatchLinesNormalizeDeepLinksAndRemoveDuplicates() throws {
        let result = try SourceListTransfer().parseLines(
            "https://github.com/owner/First.git\n"
                + "kagistore://source?url=https%3A%2F%2Fgithub.com%2Fowner%2FFirst\n"
                + "https://feeds.example.org/catalog.json\n"
                + "not a URL\n"
        )

        XCTAssertEqual(result.entries.count, 2)
        XCTAssertEqual(result.entries[0].url.absoluteString, "https://github.com/owner/First")
        XCTAssertEqual(result.entries[0].name, "First")
        XCTAssertEqual(result.duplicateCount, 1)
    }

    func testJSONExportRoundTripsNamesAndOptionalMirrors() throws {
        let url = try SourceFeedParser().normalizeSourceURL("https://feeds.example.org/main.json")
        let mirror = try SourceFeedParser().normalizeSourceURL("https://backup.example.org/main.json")
        let input = [SourceTransferEntry(name: "Main", url: url, mirrorURL: mirror)]
        let codec = SourceListTransfer()

        let json = try codec.encodeJSON(input)
        let decoded = try codec.parse(data: json)
        XCTAssertEqual(decoded.entries, input)
        XCTAssertEqual(decoded.duplicateCount, 0)
        XCTAssertEqual(try codec.encodeText(input), url.absoluteString)
    }

    func testUnsupportedDocumentVersionIsRejected() throws {
        let data = Data(#"{"formatVersion":2,"sources":[{"name":"Main","url":"https://feed.example.org/repo.json"}]}"#.utf8)

        XCTAssertThrowsError(try SourceListTransfer().parse(data: data)) { error in
            XCTAssertEqual(error as? SourceListTransfer.TransferError, .unsupportedFormatVersion(2))
        }
    }

    func testMirrorFetchPlanTriesPrimaryBeforeDistinctBackup() throws {
        let primary = try SourceFeedParser().normalizeSourceURL("https://feed.example.org/main.json")
        let mirror = try SourceFeedParser().normalizeSourceURL("https://backup.example.org/main.json")
        XCTAssertEqual(
            SourceFeedFetchPlan(primaryURL: primary, mirrorURL: mirror).endpoints,
            [primary, mirror]
        )
        XCTAssertEqual(SourceFeedFetchPlan(primaryURL: primary, mirrorURL: primary).endpoints, [primary])
    }

    func testPlainURLArrayImportsAndInvalidListsFailClearly() throws {
        let data = try JSONEncoder().encode(["https://feed.example.org/repo.json"])
        let result = try SourceListTransfer().parse(data: data)
        XCTAssertEqual(result.entries.count, 1)
        XCTAssertThrowsError(try SourceListTransfer().parseLines("\n  # empty\nnot a URL"))
    }
}
