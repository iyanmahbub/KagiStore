//
//  RemotePairingEncryptedControlStreamTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemotePairingEncryptedControlStreamTests: XCTestCase {
    private let secret = Data((0..<32).map { UInt8($0) })

    private func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var value = counter.littleEndian
        let bytes =
            withUnsafeBytes(of: &value) { Data($0) }
            + Data(repeating: 0, count: 4)
        return try! ChaChaPoly.Nonce(data: bytes)
    }

    private func serverSeal(_ plaintext: Data, sequence: UInt64) throws -> Data {
        let key = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            salt: Data(), info: Data("ServerEncrypt-main".utf8), outputByteCount: 32)
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: nonce(sequence))
        return box.ciphertext + box.tag
    }

    func testRequestAndResponseShareSequence() throws {
        let stream = try RemotePairingEncryptedControlStream(authenticatedSharedSecret: secret)
        let request = Data(#"{"request":{"_0":{"ping":{}}}}"#.utf8)
        _ = try stream.seal(request)
        XCTAssertEqual(stream.encryptedSequenceNumber, 0)
        XCTAssertTrue(stream.hasOutstandingRequest)
        XCTAssertThrowsError(try stream.seal(request))
        let response = try serverSeal(Data(#"{"response":{"_1":{}}}"#.utf8), sequence: 0)
        XCTAssertEqual(try stream.open(response), Data(#"{"response":{"_1":{}}}"#.utf8))
        XCTAssertEqual(stream.encryptedSequenceNumber, 1)
        XCTAssertFalse(stream.hasOutstandingRequest)
        _ = try stream.seal(request)
        XCTAssertEqual(stream.encryptedSequenceNumber, 1)
    }

    func testClientKeyAndRawSocketEnvelopeShape() throws {
        let stream = try RemotePairingEncryptedControlStream(authenticatedSharedSecret: secret)
        let plaintext = Data(#"{"request":{"_0":{"createListener":{}}}}"#.utf8)
        let ciphertext = try stream.seal(plaintext)
        let key = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret), salt: Data(),
            info: Data("ClientEncrypt-main".utf8), outputByteCount: 32)
        let box = try ChaChaPoly.SealedBox(
            nonce: nonce(0), ciphertext: Data(ciphertext.dropLast(16)),
            tag: Data(ciphertext.suffix(16)))
        XCTAssertEqual(try ChaChaPoly.open(box, using: key), plaintext)

        let envelope = try RemotePairingEncryptedMessage.envelope(
            ciphertext: ciphertext, origin: .host, sequenceNumber: 12)
        XCTAssertEqual(
            envelope.root.value(
                at: ["message", "streamEncrypted", "_0"])?.stringValue,
            ciphertext.base64EncodedString())
        XCTAssertEqual(try RemotePairingEncryptedMessage.ciphertext(from: envelope), ciphertext)
    }

    func testServerResponseUsesSameSequenceAndEnvelopeParser() throws {
        let stream = try RemotePairingEncryptedControlStream(authenticatedSharedSecret: secret)
        _ = try stream.seal(Data(#"{"request":{}}"#.utf8))
        let responseBytes = Data(#"{"response":{"_1":{"port":50000}}}"#.utf8)
        let encrypted = try serverSeal(responseBytes, sequence: 0)
        let envelope = try RemotePairingEncryptedMessage.envelope(
            ciphertext: encrypted, origin: .device, sequenceNumber: 12)
        XCTAssertEqual(
            try stream.open(RemotePairingEncryptedMessage.ciphertext(from: envelope)),
            responseBytes)
    }

    func testReplayTamperingAndTruncationFailClosed() throws {
        let replay = try RemotePairingEncryptedControlStream(authenticatedSharedSecret: secret)
        _ = try replay.seal(Data("request".utf8))
        let response = try serverSeal(Data("reply".utf8), sequence: 0)
        XCTAssertEqual(try replay.open(response), Data("reply".utf8))
        XCTAssertThrowsError(try replay.open(response))
        XCTAssertThrowsError(try replay.seal(Data("next".utf8)))

        let tampered = try RemotePairingEncryptedControlStream(authenticatedSharedSecret: secret)
        _ = try tampered.seal(Data("request".utf8))
        var bytes = response
        bytes[0] ^= 0x40
        XCTAssertThrowsError(try tampered.open(bytes))
        XCTAssertThrowsError(try tampered.seal(Data("next".utf8)))

        let truncated = try RemotePairingEncryptedControlStream(authenticatedSharedSecret: secret)
        _ = try truncated.seal(Data("request".utf8))
        XCTAssertThrowsError(try truncated.open(Data(repeating: 0, count: 15)))
    }

    func testRejectsInvalidSecretOversizeAndMalformedEnvelope() throws {
        XCTAssertThrowsError(
            try RemotePairingEncryptedControlStream(
                authenticatedSharedSecret: Data(repeating: 0, count: 31)))
        let stream = try RemotePairingEncryptedControlStream(authenticatedSharedSecret: secret)
        XCTAssertThrowsError(
            try stream.seal(
                Data(
                    repeating: 0,
                    count: RemotePairingEncryptedControlStream.maximumPlaintextByteCount + 1)))
        let plain = try RemotePairingEnvelope(
            root: .object([
                "originatedBy": .string("device"), "sequenceNumber": .number(0),
                "response": .object([:]),
            ]), originatedBy: "device", sequenceNumber: 0)
        XCTAssertThrowsError(try RemotePairingEncryptedMessage.ciphertext(from: plain))
    }
}
