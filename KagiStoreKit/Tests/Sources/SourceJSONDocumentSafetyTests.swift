//
//  SourceJSONDocumentSafetyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class SourceJSONDocumentSafetyTests: XCTestCase {
    func testRejectsDocumentsOverByteBudget() {
        XCTAssertThrowsError(
            try SourceJSONDocumentSafety.validate(
                Data("1234".utf8), maximumByteCount: 3)
        ) { error in
            guard case StoreError.decodingFailed(let detail) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(detail.contains("3-byte limit"))
        }
    }

    func testRejectsExcessiveAndMismatchedContainerNesting() {
        XCTAssertThrowsError(
            try SourceJSONDocumentSafety.validate(
                Data("[[[]]]".utf8), maximumNestingDepth: 2))
        XCTAssertThrowsError(try SourceJSONDocumentSafety.validate(Data("{]".utf8)))
    }

    func testManifestParserRejectsDeepUnknownMetadata() {
        let depth = SourceJSONDocumentSafety.maximumNestingDepth + 1
        let nested =
            String(repeating: "[", count: depth)
            + "0" + String(repeating: "]", count: depth)
        let json = "{\"name\":\"Bounded\",\"apps\":[],\"metadata\":\(nested)}"
        XCTAssertThrowsError(
            try SourceManifestParser().parse(
                Data(json.utf8),
                feedURL: URL(string: "https://bounded.test/feed.json")!))
    }

    func testContainerCharactersInsideEscapedStringsDoNotIncreaseDepth() throws {
        let json = #"{"name":"brackets [ { and quote \" works","apps":[]}"#
        try SourceJSONDocumentSafety.validate(
            Data(json.utf8), maximumNestingDepth: 2)
    }

    func testUnterminatedStringOrContainerIsRejected() {
        XCTAssertThrowsError(try SourceJSONDocumentSafety.validate(Data(#"{"apps":[]"#.utf8)))
        XCTAssertThrowsError(try SourceJSONDocumentSafety.validate(Data(#"{"name":"unfinished}"#.utf8)))
    }
}
