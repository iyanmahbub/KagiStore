//
//  RemoteXPCHTTP2DataStreamTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteXPCHTTP2DataStreamTests: XCTestCase {
    func testCollectsFragmentedBodyUntilEndStream() throws {
        var stream = RemoteXPCHTTP2DataStream(expectedContentLength: 5)
        try stream.append(Data([1, 2]), endStream: false)
        XCTAssertFalse(stream.isFinished)
        try stream.append(Data([3, 4, 5]), endStream: true)
        XCTAssertTrue(stream.isFinished)
        XCTAssertEqual(try stream.completedBody(), Data([1, 2, 3, 4, 5]))
    }

    func testRejectsBodyReadBeforeEndStream() throws {
        var stream = RemoteXPCHTTP2DataStream()
        try stream.append(Data([1]), endStream: false)
        XCTAssertThrowsError(try stream.completedBody())
    }

    func testRejectsContentLengthOverflowAndMismatch() throws {
        var overflow = RemoteXPCHTTP2DataStream(expectedContentLength: 2)
        XCTAssertThrowsError(try overflow.append(Data([1, 2, 3]), endStream: true))
        var mismatch = RemoteXPCHTTP2DataStream(expectedContentLength: 3)
        XCTAssertThrowsError(try mismatch.append(Data([1, 2]), endStream: true))
    }

    func testRejectsBodyLimitAndAppendAfterFinish() throws {
        var stream = RemoteXPCHTTP2DataStream(maximumBodyByteCount: 2)
        XCTAssertThrowsError(try stream.append(Data([1, 2, 3]), endStream: false))
        try stream.append(Data([1, 2]), endStream: true)
        XCTAssertThrowsError(try stream.append(Data([3]), endStream: true))
    }

    func testAcceptsEmptyDataFrameAndEmptyBodyEndStream() throws {
        var stream = RemoteXPCHTTP2DataStream(expectedContentLength: 0)
        try stream.append(Data(), endStream: false)
        try stream.append(Data(), endStream: true)
        XCTAssertEqual(try stream.completedBody(), Data())
    }
}
