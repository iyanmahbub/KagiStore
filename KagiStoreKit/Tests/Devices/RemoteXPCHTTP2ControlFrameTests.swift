//
//  RemoteXPCHTTP2ControlFrameTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteXPCHTTP2ControlFrameTests: XCTestCase {
    func testSettingsFrameDecodesKnownValuesAndIgnoresUnknownIdentifiers() throws {
        let payload = Data([
            0, 2, 0, 0, 0, 1,       // ENABLE_PUSH = 1
            0, 4, 0, 0, 0x40, 0,    // INITIAL_WINDOW_SIZE = 16384
            0x7f, 0xff, 0, 0, 0, 9  // Unknown setting
        ])
        let frame = RemoteXPCHTTP2Frame(type: 4, flags: 0, streamIdentifier: 0,
                                        payload: payload)
        let decoded = try XCTUnwrap(RemoteXPCHTTP2Settings.decode(frame))
        XCTAssertEqual(decoded.enablePush, true)
        XCTAssertEqual(decoded.initialWindowSize, 16_384)
    }

    func testSettingsAckRequiresEmptyPayload() throws {
        let ack = RemoteXPCHTTP2Frame(type: 4, flags: 1, streamIdentifier: 0,
                                      payload: Data())
        XCTAssertNil(try RemoteXPCHTTP2Settings.decode(ack))
        let malformed = RemoteXPCHTTP2Frame(type: 4, flags: 1, streamIdentifier: 0,
                                            payload: Data([0]))
        XCTAssertThrowsError(try RemoteXPCHTTP2Settings.decode(malformed))
    }

    func testSettingsRejectInvalidKnownValues() {
        let invalidPush = RemoteXPCHTTP2Frame(type: 4, flags: 0, streamIdentifier: 0,
                                              payload: Data([0, 2, 0, 0, 0, 2]))
        XCTAssertThrowsError(try RemoteXPCHTTP2Settings.decode(invalidPush))
        let invalidWindow = RemoteXPCHTTP2Frame(type: 4, flags: 0, streamIdentifier: 0,
            payload: Data([0, 4, 0x80, 0, 0, 0]))
        XCTAssertThrowsError(try RemoteXPCHTTP2Settings.decode(invalidWindow))
        let invalidFrameSize = RemoteXPCHTTP2Frame(type: 4, flags: 0, streamIdentifier: 0,
            payload: Data([0, 5, 0, 0, 0x3f, 0xff]))
        XCTAssertThrowsError(try RemoteXPCHTTP2Settings.decode(invalidFrameSize))
    }

    func testWindowUpdateRequiresNonzero31BitIncrement() throws {
        let frame = RemoteXPCHTTP2Frame(type: 8, flags: 0, streamIdentifier: 3,
                                        payload: Data([0, 0, 0, 7]))
        let update = try RemoteXPCHTTP2WindowUpdate.decode(frame)
        XCTAssertEqual(update.streamIdentifier, 3)
        XCTAssertEqual(update.increment, 7)
        let zero = RemoteXPCHTTP2Frame(type: 8, flags: 0, streamIdentifier: 0,
                                       payload: Data([0, 0, 0, 0]))
        XCTAssertThrowsError(try RemoteXPCHTTP2WindowUpdate.decode(zero))
    }

    func testWindowUpdateRejectsWrongLengthAndFlags() {
        let short = RemoteXPCHTTP2Frame(type: 8, flags: 0, streamIdentifier: 0,
                                        payload: Data([0, 0, 1]))
        XCTAssertThrowsError(try RemoteXPCHTTP2WindowUpdate.decode(short))
        let flags = RemoteXPCHTTP2Frame(type: 8, flags: 1, streamIdentifier: 0,
                                        payload: Data([0, 0, 0, 1]))
        XCTAssertThrowsError(try RemoteXPCHTTP2WindowUpdate.decode(flags))
    }
}
