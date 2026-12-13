// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreNetwork

final class EncryptedSourceDecoderTests: XCTestCase {
    func testPlaintextPassesThrough() throws {
        let data = Data("{\"apps\":[]}".utf8)
        XCTAssertEqual(try EncryptedSourceDecoder().decode(data), data)
    }

    func testDecodesExplicitBase64JSONEnvelope() throws {
        let payload = Data("{\"apps\":[]}".utf8)
        let envelope = try JSONSerialization.data(withJSONObject: [
            "encoding": "base64",
            "payload": payload.base64EncodedString()
        ])

        XCTAssertEqual(try EncryptedSourceDecoder().decode(envelope), payload)
    }

    func testDecryptsAuthenticatedAESGCMSourceDuringFeedParsing() throws {
        let sourceJSON = Data("""
        {"name":"Encrypted catalog","apps":[{"name":"Reader","bundleIdentifier":"org.example.reader"}]}
        """.utf8)
        let key = Data(repeating: 0x4A, count: 32)
        let sealed = try AES.GCM.seal(sourceJSON, using: SymmetricKey(data: key))
        let envelope = try XCTUnwrap(sealed.combined)
        let wrapper = try JSONSerialization.data(withJSONObject: [
            "_kagiEncrypted": [
                "algorithm": "AES-256-GCM",
                "combined": envelope.base64EncodedString()
            ]
        ])

        let sourceURL = try XCTUnwrap(URL(string: "https://example.test/feed.json"))
        let feed = try SourceFeedParser().parse(wrapper, sourceURL: sourceURL, decryptionKey: key)
        XCTAssertEqual(feed.source.name, "Encrypted catalog")
        XCTAssertEqual(feed.apps.first?.name, "Reader")
    }

    func testDecryptsSeparateAESGCMFieldsWithAuthenticatedData() throws {
        let payload = Data("{\"apps\":[]}".utf8)
        let key = Data(repeating: 0x23, count: 32)
        let authenticatedData = Data("catalog-v1".utf8)
        let sealed = try AES.GCM.seal(
            payload,
            using: SymmetricKey(data: key),
            authenticating: authenticatedData
        )
        let combined = try XCTUnwrap(sealed.combined)
        let nonce = Data(combined.prefix(12))
        let ciphertext = Data(combined.dropFirst(12).dropLast(16))
        let tag = Data(combined.suffix(16))
        let envelope = try JSONSerialization.data(withJSONObject: [
            "algorithm": "AES-256-GCM",
            "nonce": nonce.base64EncodedString(),
            "ciphertext": ciphertext.base64EncodedString(),
            "tag": tag.base64EncodedString(),
            "authenticatedData": authenticatedData.base64EncodedString()
        ])

        XCTAssertEqual(try EncryptedSourceDecoder().decode(envelope, key: key), payload)
    }

    func testEncryptedEnvelopeRequiresTheCorrectKey() throws {
        let key = Data(repeating: 0x18, count: 32)
        let sealed = try AES.GCM.seal(Data("{}".utf8), using: SymmetricKey(data: key))
        let wrapper = try JSONSerialization.data(withJSONObject: [
            "encrypted": true,
            "algorithm": "AES-GCM",
            "combined": try XCTUnwrap(sealed.combined).base64EncodedString()
        ])
        let decoder = EncryptedSourceDecoder()

        XCTAssertThrowsError(try decoder.decode(wrapper)) { error in
            XCTAssertEqual(error as? EncryptedSourceDecoder.DecodeError, .missingKey)
        }
        XCTAssertThrowsError(try decoder.decode(wrapper, key: Data(repeating: 0x19, count: 32))) { error in
            XCTAssertEqual(error as? EncryptedSourceDecoder.DecodeError, .authenticationFailed)
        }
    }

    func testRejectsOversizedPlaintext() {
        let decoder = EncryptedSourceDecoder(maximumPayloadSize: 4)
        XCTAssertThrowsError(try decoder.decode(Data(repeating: 0x41, count: 5))) { error in
            XCTAssertEqual(error as? EncryptedSourceDecoder.DecodeError, .payloadTooLarge)
        }
    }
}
