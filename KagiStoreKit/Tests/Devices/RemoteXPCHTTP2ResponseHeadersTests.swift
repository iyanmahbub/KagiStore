//
//  RemoteXPCHTTP2ResponseHeadersTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteXPCHTTP2ResponseHeadersTests: XCTestCase {
    func testAcceptsValidStatusAndContentMetadata() throws {
        let decoded = try RemoteXPCHTTP2ResponseHeaders.decode([
            .init(name: ":status", value: "200"),
            .init(name: "content-type", value: "application/x-apple-remoted"),
            .init(name: "content-length", value: "42"),
            .init(name: "te", value: "trailers"),
        ])
        XCTAssertEqual(decoded.statusCode, 200)
        XCTAssertEqual(decoded.contentLength, 42)
        XCTAssertEqual(decoded.contentType, "application/x-apple-remoted")
    }

    func testRequiresStatusAndRejectsInvalidStatus() {
        XCTAssertThrowsError(
            try RemoteXPCHTTP2ResponseHeaders.decode([
                .init(name: "content-type", value: "application/octet-stream")
            ]))
        XCTAssertThrowsError(
            try RemoteXPCHTTP2ResponseHeaders.decode([
                .init(name: ":status", value: "20x")
            ]))
    }

    func testPseudoHeadersMustPrecedeRegularHeadersAndCannotRepeat() {
        XCTAssertThrowsError(
            try RemoteXPCHTTP2ResponseHeaders.decode([
                .init(name: "content-type", value: "x"),
                .init(name: ":status", value: "200"),
            ]))
        XCTAssertThrowsError(
            try RemoteXPCHTTP2ResponseHeaders.decode([
                .init(name: ":status", value: "200"),
                .init(name: ":status", value: "204"),
            ]))
    }

    func testRejectsConnectionSpecificAndInvalidTEHeaders() {
        for name in ["connection", "upgrade", "transfer-encoding", "keep-alive"] {
            XCTAssertThrowsError(
                try RemoteXPCHTTP2ResponseHeaders.decode([
                    .init(name: ":status", value: "200"),
                    .init(name: name, value: "anything"),
                ]))
        }
        XCTAssertThrowsError(
            try RemoteXPCHTTP2ResponseHeaders.decode([
                .init(name: ":status", value: "200"),
                .init(name: "te", value: "gzip"),
            ]))
    }

    func testContentLengthDuplicatesMustAgree() throws {
        let valid = try RemoteXPCHTTP2ResponseHeaders.decode([
            .init(name: ":status", value: "200"),
            .init(name: "content-length", value: "7"),
            .init(name: "content-length", value: "7"),
        ])
        XCTAssertEqual(valid.contentLength, 7)
        XCTAssertThrowsError(
            try RemoteXPCHTTP2ResponseHeaders.decode([
                .init(name: ":status", value: "200"),
                .init(name: "content-length", value: "7"),
                .init(name: "content-length", value: "8"),
            ]))
    }

    func testRejectsUppercaseAndInvalidHeaderNames() {
        XCTAssertThrowsError(
            try RemoteXPCHTTP2ResponseHeaders.decode([
                .init(name: ":status", value: "200"),
                .init(name: "Content-Type", value: "x"),
            ]))
        XCTAssertThrowsError(
            try RemoteXPCHTTP2ResponseHeaders.decode([
                .init(name: ":status", value: "200"),
                .init(name: "bad:name", value: "x"),
            ]))
    }

    func testBoundsHeaderCountAndAggregateBytes() {
        XCTAssertThrowsError(
            try RemoteXPCHTTP2ResponseHeaders.decode(
                [.init(name: ":status", value: "200"), .init(name: "x-a", value: "b")],
                maximumFieldCount: 1))
        XCTAssertThrowsError(
            try RemoteXPCHTTP2ResponseHeaders.decode(
                [.init(name: ":status", value: "200")],
                maximumAggregateBytes: 2))
    }
}
