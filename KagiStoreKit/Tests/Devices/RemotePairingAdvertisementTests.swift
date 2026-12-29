//
//  RemotePairingAdvertisementTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// A tag a swept address publishes is only evidence when it is the tag the
/// pairing key produces for that exact identifier. Everything else — a missing
/// tag, a shortened one, a tag for another device — must read as "not paired".
final class RemotePairingAdvertisementTests: XCTestCase {
    private let key = Array(UInt8(0)..<UInt8(16))

    private func advertised(
        _ identifier: String = "device-a",
        key: [UInt8]? = nil
    ) -> RemotePairingAdvertisement {
        let tag = RemotePairingAuthTag.digest(identifier: identifier, key: key ?? self.key)
        return RemotePairingAdvertisement(
            identifier: identifier, txtRecord: ["authTag": tag?.hex ?? ""])
    }

    func testAHexTagIsEightBytesAndRoundTrips() {
        let tag = RemotePairingAuthTag(hex: "A1B2C3D4E5F60718")
        XCTAssertEqual(tag?.bytes.count, RemotePairingAuthTag.byteCount)
        XCTAssertEqual(tag?.hex, "a1b2c3d4e5f60718")
        XCTAssertEqual(RemotePairingAuthTag(hex: "a1b2c3d4e5f60718"), tag)
    }

    func testAShortOrMalformedTagIsRefusedRatherThanPadded() {
        XCTAssertNil(RemotePairingAuthTag(hex: "a1b2"))
        XCTAssertNil(RemotePairingAuthTag(hex: "a1b2c3d4e5f6071800"))
        XCTAssertNil(RemotePairingAuthTag(hex: "zzb2c3d4e5f60718"))
        XCTAssertNil(RemotePairingAuthTag(bytes: [1, 2, 3]))
    }

    func testTheDigestIsStableAndIdentifierBound() {
        let first = RemotePairingAuthTag.digest(identifier: "device-a", key: key)
        let again = RemotePairingAuthTag.digest(identifier: "device-a", key: key)
        let other = RemotePairingAuthTag.digest(identifier: "device-b", key: key)
        XCTAssertEqual(first, again)
        XCTAssertNotEqual(first, other)
        XCTAssertFalse(first?.matches(other!) ?? true)
    }

    func testTheDigestNeedsAFullKey() {
        XCTAssertNil(RemotePairingAuthTag.digest(identifier: "device-a", key: [0, 1, 2]))
        XCTAssertNil(RemotePairingAuthTag.digest(identifier: "device-a", key: []))
    }

    func testAMatchingTagIsTheOnlyMatchedCase() {
        XCTAssertEqual(advertised().match(against: key), .matched)
        XCTAssertEqual(advertised("device-b").match(against: key), .mismatched)

        let absent = RemotePairingAdvertisement(identifier: "device-a", txtRecord: [:])
        XCTAssertEqual(absent.match(against: key), .absent)
        XCTAssertNil(absent.authTag)
    }

    func testTxtKeysAreMatchedCaseInsensitively() {
        let tag = RemotePairingAuthTag.digest(identifier: "device-a", key: key)!
        let dict = RemotePairingAdvertisement(
            identifier: "device-a", txtRecord: ["AUTHTAG": tag.hex, "VER": "1", "Model": "iPhone18,1"])
        XCTAssertEqual(dict.authTag, tag)
        XCTAssertEqual(dict.protocolVersion, "1")
        XCTAssertEqual(dict.model, "iPhone18,1")
    }

    func testMetadataIsBoundedAndStrippedOfControlCharacters() {
        let advertisement = RemotePairingAdvertisement(
            identifier: String(repeating: "a", count: 300) + "\u{0}",
            txtRecord: [
                "authTag": "not-hex",
                "ver": String(repeating: "9", count: 90),
                "model": "iPhone\u{7}18,1",
            ])
        XCTAssertEqual(advertisement.identifier.count, 100)
        XCTAssertNil(advertisement.authTag)
        XCTAssertEqual(advertisement.protocolVersion?.count, 24)
        XCTAssertEqual(advertisement.model, "iPhone18,1")
    }

    func testStatusCopyNeverClaimsAPairing() {
        let withTag = advertised().statusText.lowercased()
        let withoutTag = RemotePairingAdvertisement(identifier: "device-a", txtRecord: [:])
            .statusText.lowercased()
        for text in [withTag, withoutTag] {
            XCTAssertFalse(text.contains("paired with"))
            XCTAssertFalse(text.contains("trusted"))
        }
        XCTAssertTrue(withoutTag.contains("cannot be used"))
    }
}
