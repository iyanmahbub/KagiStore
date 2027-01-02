//
//  RemoteXPCHTTP2RequestEncoderTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class RemoteXPCHTTP2RequestEncoderTests: XCTestCase {
    func testEncodesRequestAndRoundTripsThroughHPACKDecoder() throws {
        let fields = [
            RemoteXPCHPACKDecoder.HeaderField(name: ":method", value: "POST"),
            RemoteXPCHPACKDecoder.HeaderField(name: ":scheme", value: "https"),
            RemoteXPCHPACKDecoder.HeaderField(name: ":authority", value: "device.local"),
            RemoteXPCHPACKDecoder.HeaderField(name: ":path", value: "/"),
            RemoteXPCHPACKDecoder.HeaderField(name: "content-type", value: "application/x-apple-remotexpc"),
        ]
        let block = try RemoteXPCHTTP2RequestEncoder.encodeHeaderBlock(fields)
        var decoder = RemoteXPCHPACKDecoder()
        XCTAssertEqual(try decoder.decode(block), fields)
    }

    func testSplitsLargeHeaderBlockIntoHeadersAndContinuation() throws {
        let fields = [
            RemoteXPCHPACKDecoder.HeaderField(name: ":method", value: "POST"),
            RemoteXPCHPACKDecoder.HeaderField(name: ":scheme", value: "https"),
            RemoteXPCHPACKDecoder.HeaderField(name: ":authority", value: "device.local"),
            RemoteXPCHPACKDecoder.HeaderField(name: ":path", value: "/"),
            RemoteXPCHPACKDecoder.HeaderField(name: "x-payload", value: String(repeating: "a", count: 40)),
        ]
        let frames = try RemoteXPCHTTP2RequestEncoder.encode(
            fields, streamIdentifier: 1, maximumFrameSize: 16)
        XCTAssertGreaterThan(frames.count, 1)
        XCTAssertEqual(frames.first?.type, 0x1)
        XCTAssertEqual(frames.first?.flags, 0)
        XCTAssertTrue(frames.dropFirst().allSatisfy { $0.type == 0x9 })
        XCTAssertEqual(frames.last?.flags, 0x4)
        var decoder = RemoteXPCHPACKDecoder()
        XCTAssertEqual(try decoder.decode(Data(frames.flatMap { Array($0.payload) })), fields)
    }

    func testRejectsInvalidStreamAndHeaderOrdering() throws {
        let fields = [
            RemoteXPCHPACKDecoder.HeaderField(name: ":method", value: "POST"),
            RemoteXPCHPACKDecoder.HeaderField(name: "content-type", value: "x"),
            RemoteXPCHPACKDecoder.HeaderField(name: ":path", value: "/"),
        ]
        XCTAssertThrowsError(try RemoteXPCHTTP2RequestEncoder.encode(fields, streamIdentifier: 2))
        XCTAssertThrowsError(try RemoteXPCHTTP2RequestEncoder.encodeHeaderBlock(fields))
    }

    func testRejectsConnectionSpecificHeader() throws {
        let fields = [
            RemoteXPCHPACKDecoder.HeaderField(name: ":method", value: "POST"),
            RemoteXPCHPACKDecoder.HeaderField(name: ":scheme", value: "https"),
            RemoteXPCHPACKDecoder.HeaderField(name: ":path", value: "/"),
            RemoteXPCHPACKDecoder.HeaderField(name: "connection", value: "keep-alive"),
        ]
        XCTAssertThrowsError(try RemoteXPCHTTP2RequestEncoder.encodeHeaderBlock(fields))
    }
}
