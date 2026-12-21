//
//  GrandSlamSRPCryptoTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class GrandSlamSRPCryptoTests: XCTestCase {
    func testBignumBridgeSplitsPublicInitFromSharedKeyCompletion() throws {
        let modulus = Data(repeating: 0xFF, count: 256)
        let session = try GrandSlamSRPCryptoSession(modulus: modulus)
        XCTAssertEqual(session.clientPublic.count, modulus.count)
        XCTAssertNotEqual(session.clientPublic, Data(repeating: 0, count: modulus.count))

        let key = try session.finish(
            serverPublic: Data([0x02]),
            verifierExponent: Data(repeating: 0x11, count: 32),
            multiplier: Data(repeating: 0x22, count: 32),
            scramblingParameter: Data(repeating: 0x33, count: 32))
        XCTAssertEqual(key.count, 32)
        XCTAssertNotEqual(key, Data(repeating: 0, count: 32))
        XCTAssertThrowsError(
            try session.finish(
                serverPublic: Data([0x02]),
                verifierExponent: Data(repeating: 0x11, count: 32),
                multiplier: Data(repeating: 0x22, count: 32),
                scramblingParameter: Data(repeating: 0x33, count: 32))
        ) { error in
            XCTAssertEqual(error as? GrandSlamSRPCryptoError, .alreadyFinished)
        }
    }

    func testZeroServerPublicValueIsRejected() throws {
        let session = try GrandSlamSRPCryptoSession(modulus: Data(repeating: 0xFF, count: 256))
        XCTAssertThrowsError(
            try session.finish(
                serverPublic: Data([0x00]),
                verifierExponent: Data(repeating: 0x11, count: 32),
                multiplier: Data(repeating: 0x22, count: 32),
                scramblingParameter: Data(repeating: 0x33, count: 32)))
    }

    func testMalformedModulusFailsBeforeCallingNativeBoundary() {
        XCTAssertThrowsError(try GrandSlamSRPCryptoSession(modulus: Data(repeating: 0x01, count: 64))) { error in
            XCTAssertEqual(error as? GrandSlamSRPCryptoError, .invalidParameters)
        }
    }
}
