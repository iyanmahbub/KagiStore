//
//  HTTPByteRangeTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class HTTPByteRangeTests: XCTestCase {
    func testFullAndOpenEndedRanges() {
        XCTAssertEqual(HTTPByteRange.resolve(nil, fileSize: 1_000), .full(length: 1_000))
        XCTAssertEqual(HTTPByteRange.resolve("items=0-5", fileSize: 1_000), .full(length: 1_000))
        XCTAssertEqual(HTTPByteRange.resolve("bytes=100-", fileSize: 1_000), .partial(100...999))
        XCTAssertEqual(HTTPByteRange.resolve("bytes=0-", fileSize: 1_000), .partial(0...999))
    }

    func testClosedAndSuffixRangesAreClamped() {
        XCTAssertEqual(HTTPByteRange.resolve("bytes=100-199", fileSize: 1_000), .partial(100...199))
        XCTAssertEqual(HTTPByteRange.resolve("bytes=900-5000", fileSize: 1_000), .partial(900...999))
        XCTAssertEqual(HTTPByteRange.resolve("bytes=-200", fileSize: 1_000), .partial(800...999))
        XCTAssertEqual(HTTPByteRange.resolve("bytes=-5000", fileSize: 1_000), .partial(0...999))
    }

    func testImpossibleRangesAreUnsatisfiable() {
        XCTAssertEqual(HTTPByteRange.resolve("bytes=1000-", fileSize: 1_000), .unsatisfiable)
        XCTAssertEqual(HTTPByteRange.resolve("bytes=9-3", fileSize: 1_000), .unsatisfiable)
        XCTAssertEqual(HTTPByteRange.resolve("bytes=-0", fileSize: 1_000), .unsatisfiable)
        XCTAssertEqual(HTTPByteRange.resolve("bytes=0-0", fileSize: 0), .unsatisfiable)
    }

    func testMultipleAndMalformedRangesFallBackToWholeFile() {
        XCTAssertEqual(HTTPByteRange.resolve("bytes=0-1,5-9", fileSize: 1_000), .full(length: 1_000))
        XCTAssertEqual(HTTPByteRange.resolve("bytes=abc-def", fileSize: 1_000), .full(length: 1_000))
        XCTAssertEqual(HTTPByteRange.resolve("bytes=1-2-3", fileSize: 1_000), .full(length: 1_000))
        XCTAssertEqual(HTTPByteRange.resolve("bytes=9223372036854775808-", fileSize: 1_000), .full(length: 1_000))
    }
}
