//
//  CodeDirectoryCMSBindingTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreKit

final class CodeDirectoryCMSBindingTests: XCTestCase {
    private func directory(
        slot: Int, type: UInt8, fill: UInt8
    ) -> SignatureVerifier.CodeDirectoryHashInput {
        var bytes = Data(repeating: fill, count: 96)
        bytes[37] = type
        return SignatureVerifier.CodeDirectoryHashInput(slot: slot, bytes: bytes, hashType: type)
    }

    func testHashAgilityV1RequiresTheExactSortedTruncatedCdHashList() throws {
        let sha384 = directory(slot: 0x1000, type: 4, fill: 0x44)
        let sha1 = directory(slot: 0x1001, type: 1, fill: 0x11)
        let sha1Hash = Data(CryptoKit.Insecure.SHA1.hash(data: sha1.bytes).prefix(20))
        let sha384Hash = Data(CryptoKit.SHA384.hash(data: sha384.bytes).prefix(20))
        let valid = try PropertyListSerialization.data(
            fromPropertyList: ["cdhashes": [sha1Hash, sha384Hash]],
            format: .xml,
            options: 0)

        XCTAssertEqual(
            SignatureVerifier.verifyHashAgilityV1(valid, directories: [sha384, sha1]), true)

        let tampered = try PropertyListSerialization.data(
            fromPropertyList: ["cdhashes": [sha1Hash, Data(repeating: 0, count: 20)]],
            format: .xml,
            options: 0)
        XCTAssertEqual(
            SignatureVerifier.verifyHashAgilityV1(tampered, directories: [sha384, sha1]), false)
        XCTAssertEqual(
            SignatureVerifier.verifyHashAgilityV1(valid, directories: [sha384, sha384]), false)
    }

    func testAlternateDirectoryBindingUsesOnlyExplicitAgilityEvidence() {
        let primary = directory(slot: 0, type: 2, fill: 0x22)
        let alternate = directory(slot: 0x1000, type: 4, fill: 0x44)
        let inputs = [primary, alternate]

        let v1Only = SignatureVerifier.hashAgilityDirectoryBindings(
            inputs, primaryBindingVerified: true,
            v1Present: true, v1Verified: true,
            v2Present: false, v2Verified: nil)
        XCTAssertEqual(v1Only[0], true)
        XCTAssertEqual(v1Only[0x1000], true)

        let noAgility = SignatureVerifier.hashAgilityDirectoryBindings(
            inputs, primaryBindingVerified: true,
            v1Present: false, v1Verified: nil,
            v2Present: false, v2Verified: nil)
        XCTAssertEqual(noAgility[0], true)
        XCTAssertNil(noAgility[0x1000])

        let contradictoryAttributes = SignatureVerifier.hashAgilityDirectoryBindings(
            inputs, primaryBindingVerified: true,
            v1Present: true, v1Verified: true,
            v2Present: true, v2Verified: false)
        XCTAssertEqual(contradictoryAttributes[0x1000], false)

        let unsupportedAlternate = directory(slot: 0x1001, type: 9, fill: 0x99)
        let unsupported = SignatureVerifier.hashAgilityDirectoryBindings(
            [primary, unsupportedAlternate], primaryBindingVerified: true,
            v1Present: true, v1Verified: true,
            v2Present: false, v2Verified: nil)
        XCTAssertNil(unsupported[0x1001])
    }

    func testHashAgilityV2BindsFullCodeDirectoryDigestByAlgorithmOID() {
        let primary = directory(slot: 0, type: 2, fill: 0x22)
        let fullDigest = Data(CryptoKit.SHA256.hash(data: primary.bytes))
        var agileHash = DERBuilder()
        agileHash.appendOID("2.16.840.1.101.3.4.2.1")
        agileHash.appendTLV(tag: 0x04, content: fullDigest)
        let encoded = DERBuilder.wrapped(tag: 0x30, content: agileHash.data)

        XCTAssertEqual(
            SignatureVerifier.verifyHashAgilityV2(
                [encoded], malformed: false, directories: [primary]),
            true)

        var altered = DERBuilder()
        altered.appendOID("2.16.840.1.101.3.4.2.1")
        altered.appendTLV(tag: 0x04, content: Data(repeating: 0, count: 32))
        XCTAssertEqual(
            SignatureVerifier.verifyHashAgilityV2(
                [DERBuilder.wrapped(tag: 0x30, content: altered.data)],
                malformed: false,
                directories: [primary]),
            false)
    }
}
