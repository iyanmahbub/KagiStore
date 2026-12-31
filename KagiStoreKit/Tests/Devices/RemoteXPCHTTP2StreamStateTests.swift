//
//  RemoteXPCHTTP2StreamStateTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteXPCHTTP2StreamStateTests: XCTestCase {
    func testClientPrefaceMatchesHTTP2WirePreface() {
        XCTAssertEqual(
            String(data: RemoteXPCHTTP2StreamState.clientConnectionPreface, encoding: .utf8),
            "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
        )
    }

    func testRequestAndResponseEndStreamTransitions() throws {
        var state = RemoteXPCHTTP2StreamState()
        try state.sendInitialHeaders(on: 1, endStream: false)
        XCTAssertEqual(state.state(for: 1), .open)
        try state.receiveHeaders(on: 1, endStream: false)
        XCTAssertEqual(state.state(for: 1), .open)
        try state.receiveData(on: 1, endStream: true)
        XCTAssertEqual(state.state(for: 1), .halfClosedRemote)
        try state.sendEndStream(on: 1)
        XCTAssertEqual(state.state(for: 1), .closed)
    }

    func testResponseDataBeforeHeadersIsRejected() throws {
        var state = RemoteXPCHTTP2StreamState()
        try state.sendInitialHeaders(on: 1, endStream: false)
        XCTAssertThrowsError(try state.receiveData(on: 1, endStream: false))
    }

    func testRequestHalfCloseCanReceiveResponseData() throws {
        var state = RemoteXPCHTTP2StreamState()
        try state.sendInitialHeaders(on: 1, endStream: true)
        XCTAssertEqual(state.state(for: 1), .halfClosedLocal)
        try state.receiveHeaders(on: 1, endStream: false)
        try state.receiveData(on: 1, endStream: true)
        XCTAssertEqual(state.state(for: 1), .closed)
    }

    func testDuplicateAndEvenClientStreamIdentifiersAreRejected() throws {
        var state = RemoteXPCHTTP2StreamState()
        try state.sendInitialHeaders(on: 1, endStream: false)
        XCTAssertThrowsError(try state.sendInitialHeaders(on: 1, endStream: false))
        XCTAssertThrowsError(try state.sendInitialHeaders(on: 2, endStream: false))
        try state.sendInitialHeaders(on: 3, endStream: false)
    }

    func testClientStreamIdentifierCannotUseReservedHighBit() {
        var state = RemoteXPCHTTP2StreamState()
        XCTAssertThrowsError(try state.sendInitialHeaders(on: 0x8000_0001, endStream: false))
    }

    func testClientStreamIdentifiersMustIncreaseMonotonically() throws {
        var state = RemoteXPCHTTP2StreamState()
        try state.sendInitialHeaders(on: 3, endStream: false)
        XCTAssertThrowsError(try state.sendInitialHeaders(on: 1, endStream: false))
        try state.sendInitialHeaders(on: 5, endStream: false)
        XCTAssertEqual(state.activeStreamCount, 2)
    }

    func testPeerConcurrentStreamLimitIsEnforced() throws {
        var state = RemoteXPCHTTP2StreamState()
        state.applyPeerMaximumConcurrentStreams(1)
        try state.sendInitialHeaders(on: 1, endStream: false)
        XCTAssertThrowsError(try state.sendInitialHeaders(on: 3, endStream: false))
        try state.reset(1)
        try state.sendInitialHeaders(on: 3, endStream: false)
    }

    func testDataAfterRemoteEndStreamIsRejected() throws {
        var state = RemoteXPCHTTP2StreamState()
        try state.sendInitialHeaders(on: 1, endStream: false)
        try state.receiveHeaders(on: 1, endStream: false)
        try state.receiveData(on: 1, endStream: true)
        XCTAssertThrowsError(try state.receiveData(on: 1, endStream: false))
        XCTAssertThrowsError(try state.receiveHeaders(on: 1, endStream: false))
    }

    func testResetClosesActiveStreamAndCannotResetTwice() throws {
        var state = RemoteXPCHTTP2StreamState()
        try state.sendInitialHeaders(on: 1, endStream: false)
        try state.reset(1)
        XCTAssertEqual(state.state(for: 1), .closed)
        XCTAssertThrowsError(try state.reset(1))
    }
}
