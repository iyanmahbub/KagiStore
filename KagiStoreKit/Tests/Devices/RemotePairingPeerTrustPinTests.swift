//
//  RemotePairingPeerTrustPinTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemotePairingPeerTrustPinTests: XCTestCase {
    private func remotePairingRecord(
        host: Curve25519.Signing.PrivateKey,
        peerUDID: String,
        peerIdentifier: String? = nil,
        peerPublicKey: Data? = nil
    ) throws -> PairingRecord {
        var values: [String: Any] = [
            "identifier": "HOST-ID",
            "public_key": host.publicKey.rawRepresentation,
            "private_key": host.rawRepresentation,
            "peer_udid": peerUDID,
        ]
        if let peerIdentifier {
            values["peer_identifier"] = peerIdentifier
        }
        if let peerPublicKey {
            values["peer_public_key"] = peerPublicKey
        }
        let payload = try PropertyListSerialization.data(
            fromPropertyList: values, format: .xml, options: 0)
        return try PairingRecord.importPlist(payload)
    }

    func testPinRequiresExactUserEnteredFingerprintAndRoundTripsInVault() throws {
        let peer = Curve25519.Signing.PrivateKey()
        let publicKey = peer.publicKey.rawRepresentation
        let fingerprint = try RemotePairingPeerTrustPin.fingerprint(for: publicKey)
        let pin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: "DEVICE-UDID",
            peerIdentifier: "DEVICE-PAIRING-ID",
            publicKey: publicKey,
            typedFingerprint: fingerprint.lowercased()
        )
        let vault = InMemoryCredentialVault()
        let store = RemotePairingPeerTrustStore(vault: vault, namespace: "test.peer-trust")
        try store.save(pin)
        XCTAssertEqual(try store.load(deviceUDID: "DEVICE-UDID"), pin)
        XCTAssertNoThrow(
            try store.credential(
                for: remotePairingRecord(
                    host: Curve25519.Signing.PrivateKey(),
                    peerUDID: "DEVICE-UDID",
                    peerIdentifier: "DEVICE-PAIRING-ID"
                )))
        try store.remove(deviceUDID: "DEVICE-UDID")
        XCTAssertThrowsError(try store.load(deviceUDID: "DEVICE-UDID"))
    }

    func testPinRejectsFingerprintMismatch() throws {
        let peer = Curve25519.Signing.PrivateKey()
        XCTAssertThrowsError(
            try RemotePairingPeerTrustPin.confirm(
                deviceUDID: "DEVICE-UDID",
                peerIdentifier: "DEVICE-PAIRING-ID",
                publicKey: peer.publicKey.rawRepresentation,
                typedFingerprint: String(repeating: "0", count: 64)
            )
        ) { error in
            XCTAssertEqual(error as? RemotePairingPeerTrustPin.TrustError, .fingerprintMismatch)
        }
    }

    func testPinRejectsInvalidKeyAndIdentity() throws {
        XCTAssertThrowsError(
            try RemotePairingPeerTrustPin.confirm(
                deviceUDID: "DEVICE-UDID",
                peerIdentifier: "DEVICE-PAIRING-ID",
                publicKey: Data(repeating: 0, count: 31),
                typedFingerprint: ""
            ))
        let peer = Curve25519.Signing.PrivateKey()
        XCTAssertThrowsError(
            try RemotePairingPeerTrustPin.confirm(
                deviceUDID: "DEVICE-UDID\0",
                peerIdentifier: "DEVICE-PAIRING-ID",
                publicKey: peer.publicKey.rawRepresentation,
                typedFingerprint: try RemotePairingPeerTrustPin.fingerprint(
                    for: peer.publicKey.rawRepresentation
                )
            ))
        XCTAssertThrowsError(
            try RemotePairingPeerTrustPin.confirm(
                deviceUDID: "DEVICE-UDID",
                peerIdentifier: "DEVICE-PAIRING-ID\0",
                publicKey: peer.publicKey.rawRepresentation,
                typedFingerprint: try RemotePairingPeerTrustPin.fingerprint(
                    for: peer.publicKey.rawRepresentation
                )
            ))
    }

    func testPairVerifyCredentialRequiresMatchingDeviceIdentity() throws {
        let host = Curve25519.Signing.PrivateKey()
        let peer = Curve25519.Signing.PrivateKey()
        let payload = try PropertyListSerialization.data(
            fromPropertyList: [
                "identifier": "HOST-ID",
                "public_key": host.publicKey.rawRepresentation,
                "private_key": host.rawRepresentation,
                "peer_udid": "DEVICE-UDID",
            ], format: .xml, options: 0)
        let record = try PairingRecord.importPlist(payload)
        let pin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: "DEVICE-UDID",
            peerIdentifier: "DEVICE-PAIRING-ID",
            publicKey: peer.publicKey.rawRepresentation,
            typedFingerprint: try RemotePairingPeerTrustPin.fingerprint(
                for: peer.publicKey.rawRepresentation
            )
        )
        XCTAssertNoThrow(
            try RemotePairingPairVerifyCredential(
                record: record, trustedPeer: pin
            ))
        let wrongPin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: "OTHER-DEVICE",
            peerIdentifier: "DEVICE-PAIRING-ID",
            publicKey: peer.publicKey.rawRepresentation,
            typedFingerprint: try RemotePairingPeerTrustPin.fingerprint(
                for: peer.publicKey.rawRepresentation
            )
        )
        XCTAssertThrowsError(
            try RemotePairingPairVerifyCredential(
                record: record, trustedPeer: wrongPin
            ))
    }

    func testPairVerifyCredentialRejectsDifferentM5PeerIdentifier() throws {
        let host = Curve25519.Signing.PrivateKey()
        let peer = Curve25519.Signing.PrivateKey()
        let record = try remotePairingRecord(
            host: host,
            peerUDID: "DEVICE-UDID",
            peerIdentifier: "PAIR-SETUP-PEER-ID"
        )
        let pin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: "DEVICE-UDID",
            peerIdentifier: "DIFFERENT-PEER-ID",
            publicKey: peer.publicKey.rawRepresentation,
            typedFingerprint: try RemotePairingPeerTrustPin.fingerprint(
                for: peer.publicKey.rawRepresentation
            )
        )

        XCTAssertThrowsError(
            try RemotePairingPairVerifyCredential(
                record: record, trustedPeer: pin
            ))
    }

    func testPairVerifyCredentialRejectsDifferentM5PeerPublicKey() throws {
        let host = Curve25519.Signing.PrivateKey()
        let authenticatedPeer = Curve25519.Signing.PrivateKey()
        let substitutedPeer = Curve25519.Signing.PrivateKey()
        let record = try remotePairingRecord(
            host: host,
            peerUDID: "DEVICE-UDID",
            peerIdentifier: "PAIR-SETUP-PEER-ID",
            peerPublicKey: authenticatedPeer.publicKey.rawRepresentation
        )
        let substitutedPin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: "DEVICE-UDID",
            peerIdentifier: "PAIR-SETUP-PEER-ID",
            publicKey: substitutedPeer.publicKey.rawRepresentation,
            typedFingerprint: try RemotePairingPeerTrustPin.fingerprint(
                for: substitutedPeer.publicKey.rawRepresentation
            )
        )

        XCTAssertThrowsError(
            try RemotePairingPairVerifyCredential(
                record: record, trustedPeer: substitutedPin
            ))
    }

    func testPairVerifyCredentialAcceptsTheM5AuthenticatedPeerPublicKey() throws {
        let host = Curve25519.Signing.PrivateKey()
        let peer = Curve25519.Signing.PrivateKey()
        let peerKey = peer.publicKey.rawRepresentation
        let record = try remotePairingRecord(
            host: host,
            peerUDID: "DEVICE-UDID",
            peerIdentifier: "PAIR-SETUP-PEER-ID",
            peerPublicKey: peerKey
        )
        let pin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: "DEVICE-UDID",
            peerIdentifier: "PAIR-SETUP-PEER-ID",
            publicKey: peerKey,
            typedFingerprint: try RemotePairingPeerTrustPin.fingerprint(for: peerKey)
        )

        XCTAssertNoThrow(
            try RemotePairingPairVerifyCredential(record: record, trustedPeer: pin)
        )
    }
}
