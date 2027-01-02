//
//  RemoteXPCHPACKDecoderTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class RemoteXPCHPACKDecoderTests: XCTestCase {
    func testDecodesIndexedStaticFields() throws {
        var decoder = RemoteXPCHPACKDecoder()
        let fields = try decoder.decode(Data([0x82, 0x86, 0x84]))
        XCTAssertEqual(
            fields,
            [
                .init(name: ":method", value: "GET"),
                .init(name: ":scheme", value: "http"),
                .init(name: ":path", value: "/"),
            ])
    }

    func testDecodesLiteralWithIndexedName() throws {
        var decoder = RemoteXPCHPACKDecoder()
        let fields = try decoder.decode(
            Data([
                0x41, 0x0f,
                0x77, 0x77, 0x77, 0x2e, 0x65, 0x78, 0x61, 0x6d,
                0x70, 0x6c, 0x65, 0x2e, 0x63, 0x6f, 0x6d,
            ]))
        XCTAssertEqual(fields, [.init(name: ":authority", value: "www.example.com")])
    }

    func testIncrementalIndexingPopulatesDynamicTable() throws {
        var decoder = RemoteXPCHPACKDecoder()
        let insertion = Data([
            0x40, 0x0a,
            0x63, 0x75, 0x73, 0x74, 0x6f, 0x6d, 0x2d, 0x6b, 0x65, 0x79,
            0x0c,
            0x63, 0x75, 0x73, 0x74, 0x6f, 0x6d, 0x2d, 0x76, 0x61, 0x6c, 0x75, 0x65,
        ])
        XCTAssertEqual(
            try decoder.decode(insertion),
            [
                .init(name: "custom-key", value: "custom-value")
            ])
        XCTAssertEqual(
            try decoder.decode(Data([0xbe])),
            [
                .init(name: "custom-key", value: "custom-value")
            ])
    }

    func testTableSizeUpdateEvictsDynamicEntries() throws {
        var decoder = RemoteXPCHPACKDecoder()
        _ = try decoder.decode(
            Data([
                0x40, 0x01, 0x78, 0x01, 0x79,
            ]))
        _ = try decoder.decode(Data([0x20]))
        XCTAssertThrowsError(try decoder.decode(Data([0xbe]))) {
            XCTAssertEqual($0 as? RemoteXPCHPACKDecoder.DecoderError, .invalidIndex)
        }
    }

    func testDecodesRFC7541HuffmanEncodedAuthority() throws {
        var decoder = RemoteXPCHPACKDecoder()
        let block = Data([
            0x41, 0x8c,
            0xf1, 0xe3, 0xc2, 0xe5, 0xf2, 0x3a, 0x6b, 0xa0, 0xab, 0x90, 0xf4, 0xff,
        ])
        XCTAssertEqual(
            try decoder.decode(block),
            [
                .init(name: ":authority", value: "www.example.com")
            ])
    }

    func testRejectsHuffmanEOSAndInvalidPadding() throws {
        var decoder = RemoteXPCHPACKDecoder()
        XCTAssertThrowsError(try decoder.decode(Data([0x00, 0x84, 0xff, 0xff, 0xff, 0xff]))) {
            XCTAssertEqual($0 as? RemoteXPCHPACKDecoder.DecoderError, .invalidHuffman)
        }
        XCTAssertThrowsError(try decoder.decode(Data([0x00, 0x81, 0x00]))) {
            XCTAssertEqual($0 as? RemoteXPCHPACKDecoder.DecoderError, .invalidHuffman)
        }
    }

    func testRejectsTruncatedStringAndInvalidIndex() throws {
        var decoder = RemoteXPCHPACKDecoder()
        XCTAssertThrowsError(try decoder.decode(Data([0x00, 0x05, 0x61]))) {
            XCTAssertEqual($0 as? RemoteXPCHPACKDecoder.DecoderError, .truncatedInput)
        }
        XCTAssertThrowsError(try decoder.decode(Data([0xff, 0x7f]))) {
            XCTAssertEqual($0 as? RemoteXPCHPACKDecoder.DecoderError, .invalidIndex)
        }
    }

    func testEnforcesHeaderListAndCountLimits() throws {
        var sizeLimited = RemoteXPCHPACKDecoder(maximumHeaderListSize: 34)
        XCTAssertThrowsError(try sizeLimited.decode(Data([0x82, 0x86]))) {
            XCTAssertEqual($0 as? RemoteXPCHPACKDecoder.DecoderError, .headerListTooLarge)
        }

        var countLimited = RemoteXPCHPACKDecoder(maximumHeaderCount: 1)
        XCTAssertThrowsError(try countLimited.decode(Data([0x82, 0x86]))) {
            XCTAssertEqual($0 as? RemoteXPCHPACKDecoder.DecoderError, .tooManyHeaders)
        }
    }

    func testRejectsLateTableSizeUpdate() throws {
        var decoder = RemoteXPCHPACKDecoder()
        XCTAssertThrowsError(try decoder.decode(Data([0x82, 0x20]))) {
            XCTAssertEqual($0 as? RemoteXPCHPACKDecoder.DecoderError, .tableSizeUpdateAfterHeader)
        }
    }
}
