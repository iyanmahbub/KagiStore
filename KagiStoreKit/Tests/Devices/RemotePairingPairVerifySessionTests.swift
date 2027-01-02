//
//  RemotePairingPairVerifySessionTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemotePairingPairVerifySessionTests: XCTestCase {
    private struct ExchangeFixture {
        let session: RemotePairingPairVerifySession
        let hostPrivate: Curve25519.Signing.PrivateKey
        let peerPrivate: Curve25519.Signing.PrivateKey
        let peerIdentifier: String
        let hostEphemeralPublic: Data
        let deviceEphemeralPrivate: Curve25519.KeyAgreement.PrivateKey
        let sharedSecret: Data
        let verifyKey: SymmetricKey
    }

    private func fixture(expectedPeerIdentifier: String = "DEVICE-PAIRING-ID") throws -> ExchangeFixture {
        let hostPrivate = Curve25519.Signing.PrivateKey()
        let peerPrivate = Curve25519.Signing.PrivateKey()
        let credential = try RemotePairingPairVerifyCredential(
            hostIdentifier: "HOST-PAIRING-ID",
            hostPrivateKey: hostPrivate.rawRepresentation,
            peerIdentifier: expectedPeerIdentifier,
            peerPublicKey: peerPrivate.publicKey.rawRepresentation)
        let session = RemotePairingPairVerifySession(credential: credential)
        let state1 = try session.begin()
        let items = try TLV8.decode([UInt8](state1))
        XCTAssertEqual(TLV8.value(of: 0x06, in: items), [0x01])
        let hostEphemeralPublic = Data(try XCTUnwrap(TLV8.value(of: 0x03, in: items)))

        let deviceEphemeral = Curve25519.KeyAgreement.PrivateKey()
        let hostPublic = try Curve25519.KeyAgreement.PublicKey(
            rawRepresentation: hostEphemeralPublic)
        let shared = try deviceEphemeral.sharedSecretFromKeyAgreement(with: hostPublic)
        let sharedSecret = shared.withUnsafeBytes { Data($0) }
        let key = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: shared,
            salt: Data("Pair-Verify-Encrypt-Salt".utf8),
            info: Data("Pair-Verify-Encrypt-Info".utf8),
            outputByteCount: 32)
        return ExchangeFixture(
            session: session,
            hostPrivate: hostPrivate,
            peerPrivate: peerPrivate,
            peerIdentifier: "DEVICE-PAIRING-ID",
            hostEphemeralPublic: hostEphemeralPublic,
            deviceEphemeralPrivate: deviceEphemeral,
            sharedSecret: sharedSecret,
            verifyKey: key)
    }

    private func nonce(_ label: String) throws -> ChaChaPoly.Nonce {
        try ChaChaPoly.Nonce(data: Data([0, 0, 0, 0]) + Data(label.utf8))
    }

    private func seal(_ plaintext: Data, key: SymmetricKey, label: String) throws -> Data {
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: nonce(label))
        return box.ciphertext + box.tag
    }

    private func open(_ ciphertext: [UInt8], key: SymmetricKey, label: String) throws -> Data {
        let data = Data(ciphertext)
        let box = try ChaChaPoly.SealedBox(
            nonce: nonce(label),
            ciphertext: Data(data.dropLast(16)),
            tag: Data(data.suffix(16)))
        return try ChaChaPoly.open(box, using: key)
    }

    private func deviceState2(
        fixture: ExchangeFixture,
        signedIdentifier: String = "DEVICE-PAIRING-ID",
        signingKey: Curve25519.Signing.PrivateKey? = nil
    ) throws -> Data {
        let devicePublic = Data(fixture.deviceEphemeralPrivate.publicKey.rawRepresentation)
        let transcript =
            devicePublic
            + Data(signedIdentifier.utf8)
            + fixture.hostEphemeralPublic
        let signature = try (signingKey ?? fixture.peerPrivate).signature(for: transcript)
        let proof = Data(
            TLV8.encode([
                TLV8.Item(type: 0x01, string: signedIdentifier),
                TLV8.Item(type: 0x0A, value: Array(signature)),
            ]))
        let encrypted = try seal(proof, key: fixture.verifyKey, label: "PV-Msg02")
        return Data(
            TLV8.encode([
                TLV8.Item(type: 0x06, value: [0x02]),
                TLV8.Item(type: 0x03, value: Array(devicePublic)),
                TLV8.Item(type: 0x05, value: Array(encrypted)),
            ]))
    }

    func testMutualPairVerifyCompletesOnlyAfterDeviceStateFour() throws {
        let f = try fixture()
        XCTAssertEqual(f.session.state, .awaitingDeviceM2)
        XCTAssertNil(f.session.authenticatedSharedSecret)

        let state3 = try XCTUnwrap(f.session.receiveDeviceMessage(deviceState2(fixture: f)))
        XCTAssertEqual(f.session.state, .awaitingDeviceM4)
        XCTAssertNil(f.session.authenticatedSharedSecret)

        let state3Items = try TLV8.decode([UInt8](state3))
        XCTAssertEqual(TLV8.value(of: 0x06, in: state3Items), [0x03])
        let encryptedHostProof = try XCTUnwrap(TLV8.value(of: 0x05, in: state3Items))
        let hostProof = try open(encryptedHostProof, key: f.verifyKey, label: "PV-Msg03")
        let hostItems = try TLV8.decode([UInt8](hostProof))
        XCTAssertEqual(
            String(bytes: try XCTUnwrap(TLV8.value(of: 0x01, in: hostItems)), encoding: .utf8),
            "HOST-PAIRING-ID")
        let hostSignature = try XCTUnwrap(TLV8.value(of: 0x0A, in: hostItems))
        let devicePublic = Data(f.deviceEphemeralPrivate.publicKey.rawRepresentation)
        let hostTranscript =
            f.hostEphemeralPublic
            + Data("HOST-PAIRING-ID".utf8)
            + devicePublic
        XCTAssertTrue(
            f.hostPrivate.publicKey.isValidSignature(
                Data(hostSignature), for: hostTranscript))

        let result = try f.session.receiveDeviceMessage(
            Data(TLV8.encode([TLV8.Item(type: 0x06, value: [0x04])])))
        XCTAssertNil(result)
        XCTAssertEqual(f.session.state, .verified)
        XCTAssertEqual(f.session.authenticatedSharedSecret, f.sharedSecret)
    }

    func testRejectsInvalidPeerSignatureAndWithholdsSharedSecret() throws {
        let f = try fixture()
        let wrongSigner = Curve25519.Signing.PrivateKey()
        XCTAssertThrowsError(
            try f.session.receiveDeviceMessage(
                deviceState2(fixture: f, signingKey: wrongSigner))
        ) { error in
            XCTAssertEqual(error as? RemotePairingPairVerifyError, .invalidPeerSignature)
        }
        XCTAssertEqual(f.session.state, .failed)
        XCTAssertNil(f.session.authenticatedSharedSecret)
    }

    func testRejectsUnexpectedPeerIdentifier() throws {
        let f = try fixture(expectedPeerIdentifier: "EXPECTED-DEVICE")
        XCTAssertThrowsError(
            try f.session.receiveDeviceMessage(
                deviceState2(fixture: f))
        ) { error in
            XCTAssertEqual(error as? RemotePairingPairVerifyError, .peerIdentityMismatch)
        }
        XCTAssertEqual(f.session.state, .failed)
        XCTAssertNil(f.session.authenticatedSharedSecret)
    }

    func testRejectsPeerErrorAndCannotRestartFailedSession() throws {
        let f = try fixture()
        let errorMessage = Data(
            TLV8.encode([
                TLV8.Item(type: 0x06, value: [0x02]),
                TLV8.Item(type: 0x07, value: [0x02]),
            ]))
        XCTAssertThrowsError(try f.session.receiveDeviceMessage(errorMessage)) { error in
            XCTAssertEqual(error as? RemotePairingPairVerifyError, .peerRejected)
        }
        XCTAssertEqual(f.session.state, .failed)
        XCTAssertThrowsError(try f.session.begin()) { error in
            XCTAssertEqual(error as? RemotePairingPairVerifyError, .invalidState)
        }
    }

    func testPairingDataEventUsesEventEnvelopeAndCarriesBase64TLV() throws {
        let bytes = Data([0x06, 0x01, 0x01])
        let envelope = try RemotePairingPairingDataEvent.envelope(
            data: bytes, startNewSession: true, sequenceNumber: 7)
        XCTAssertEqual(envelope.origin, .host)
        XCTAssertEqual(envelope.sequenceNumber, 7)
        XCTAssertEqual(
            envelope.root.value(at: ["event", "_0", "pairingData", "_0", "kind"])?.stringValue,
            "verifyManualPairing")
        XCTAssertEqual(
            envelope.root.value(
                at: ["event", "_0", "pairingData", "_0", "startNewSession"])?.boolValue, true)
        XCTAssertEqual(
            envelope.root.value(
                at: ["event", "_0", "pairingData", "_0", "data"])?.stringValue,
            bytes.base64EncodedString())
        XCTAssertNil(envelope.root.value(at: ["request"]))
    }

    func testProviderFailureBridgePreservesPairingRevocationReason() {
        let bridged = RemotePairingTransportFailure.bridge(
            RemotePairingPairVerifyError.peerRejected
        )
        XCTAssertEqual(
            RemotePairingTransportFailure.code(for: bridged),
            .pairingRejected
        )
        XCTAssertTrue(bridged.localizedDescription.localizedCaseInsensitiveContains("pair"))
    }

    func testProviderFailureBridgeSeparatesIdentityAttackFromRevocation() {
        let mismatch = RemotePairingTransportFailure.bridge(
            RemotePairingPairVerifyError.peerIdentityMismatch
        )
        let badSignature = RemotePairingTransportFailure.bridge(
            RemotePairingPairVerifyError.invalidPeerSignature
        )
        XCTAssertEqual(
            RemotePairingTransportFailure.code(for: mismatch),
            .peerIdentityMismatch
        )
        XCTAssertEqual(
            RemotePairingTransportFailure.code(for: badSignature),
            .peerAuthenticationFailed
        )
    }
}
