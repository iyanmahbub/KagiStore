//
//  RemotePairingPairSetupStrictFieldTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2027 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemotePairingPairSetupStrictFieldTests: XCTestCase {
    func testM1WithDuplicateStateIsRejectedAndPoisonsTheSession() throws {
        let session = try RemotePairingPairSetupSession(
            setupCode: "123456",
            hostName: "KagiStore",
            hostModel: "Mac17,7")
        let message = Data(
            TLV8.encode([
                TLV8.Item(type: 0x00, value: [0x00]),
                TLV8.Item(type: 0x06, value: [0x01]),
                TLV8.Item(type: 0x06, value: [0x01]),
            ]))

        XCTAssertThrowsError(try session.receive(message))
        XCTAssertEqual(session.state, .failed)
        XCTAssertNil(session.result)
    }

    func testM1WithDuplicateMethodIsRejected() throws {
        let session = try RemotePairingPairSetupSession(
            setupCode: "654321",
            hostName: "KagiStore",
            hostModel: "Mac17,7")
        let message = Data(
            TLV8.encode([
                TLV8.Item(type: 0x00, value: [0x00]),
                TLV8.Item(type: 0x00, value: [0x00]),
                TLV8.Item(type: 0x06, value: [0x01]),
            ]))

        XCTAssertThrowsError(try session.receive(message))
        XCTAssertEqual(session.state, .failed)
    }

    func testPeerAltIRKMustBePresentAndExactlySixteenBytes() throws {
        let valid = try RemotePairingPairSetupSession.requiredPeerAltIRK(
            in: .dictionary(["altIRK": .data(Array(repeating: 0x5A, count: 16))])
        )
        XCTAssertEqual(valid, Data(repeating: 0x5A, count: 16))

        XCTAssertThrowsError(
            try RemotePairingPairSetupSession.requiredPeerAltIRK(
                in: .dictionary([:])
            )
        )
        XCTAssertThrowsError(
            try RemotePairingPairSetupSession.requiredPeerAltIRK(
                in: .dictionary(["altIRK": .data(Array(repeating: 0x5A, count: 15))])
            )
        )
        XCTAssertThrowsError(
            try RemotePairingPairSetupSession.requiredPeerAltIRK(
                in: .dictionary(["altIRK": .string("not-key-material")])
            )
        )
    }
}
