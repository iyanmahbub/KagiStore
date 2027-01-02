//
//  RemotePairingSharedCredentialStoreTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import XCTest
@testable import KagiStoreKit

final class RemotePairingSharedCredentialStoreTests: XCTestCase {
    private func fixture() throws -> (PairingRecord, RemotePairingPeerTrustPin) {
        let host = Curve25519.Signing.PrivateKey()
        let peer = Curve25519.Signing.PrivateKey()
        let peerKey = peer.publicKey.rawRepresentation
        let payload = try PropertyListSerialization.data(
            fromPropertyList: [
                "identifier": "HOST-IDENTITY",
                "public_key": host.publicKey.rawRepresentation,
                "private_key": host.rawRepresentation,
                "peer_udid": "00008110-001234567890001E",
                "peer_identifier": "peer.test",
                "peer_public_key": peerKey,
                "peer_alt_irk": Data(repeating: 0x24, count: 16),
            ] as [String: Any],
            format: .binary,
            options: 0
        )
        let record = try PairingRecord.importPlist(payload)
        let fingerprint = try RemotePairingPeerTrustPin.fingerprint(for: peerKey)
        let pin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: record.deviceUDID,
            peerIdentifier: "peer.test",
            publicKey: peerKey,
            typedFingerprint: fingerprint
        )
        return (record, pin)
    }

    func testStageAndLoadUsesCanonicalPeerTrustStore() throws {
        let vault = InMemoryCredentialVault()
        let store = try RemotePairingSharedCredentialStore(vault: vault)
        let (record, pin) = try fixture()

        try store.stage(pairingRecord: record, trustPin: pin)

        XCTAssertEqual(try store.loadPairingRecord(deviceUDID: record.deviceUDID), record)
        XCTAssertEqual(try store.loadTrustPin(deviceUDID: record.deviceUDID), pin)
        XCTAssertNoThrow(try store.trustStore().credential(for: record))
    }

    func testStageRejectsIdentityMismatch() throws {
        let store = try RemotePairingSharedCredentialStore(vault: InMemoryCredentialVault())
        let (record, pin) = try fixture()
        let mismatched = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: "00008110-009999999999001E",
            peerIdentifier: pin.peerIdentifier,
            publicKey: pin.publicKey,
            typedFingerprint: pin.fingerprint
        )

        XCTAssertThrowsError(try store.stage(pairingRecord: record, trustPin: mismatched))
    }

    func testRemoveDeletesStagedRecordAndTrustPin() throws {
        let vault = InMemoryCredentialVault()
        let store = try RemotePairingSharedCredentialStore(vault: vault)
        let (record, pin) = try fixture()
        try store.stage(pairingRecord: record, trustPin: pin)

        try store.remove(deviceUDID: record.deviceUDID)

        XCTAssertThrowsError(try store.loadPairingRecord(deviceUDID: record.deviceUDID))
        XCTAssertThrowsError(try store.loadTrustPin(deviceUDID: record.deviceUDID))
    }
    func testFailedTrustPinWriteRestoresPreviousCredentialPair() throws {
        let vault = FailOnceTrustWriteVault()
        let store = try RemotePairingSharedCredentialStore(vault: vault)
        let (record, oldPin) = try fixture()
        try store.stage(pairingRecord: record, trustPin: oldPin)

        let replacementKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let replacementFingerprint = try RemotePairingPeerTrustPin.fingerprint(for: replacementKey)
        let replacementPin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: record.deviceUDID,
            peerIdentifier: "peer.replacement",
            publicKey: replacementKey,
            typedFingerprint: replacementFingerprint
        )
        let replacementRecord = PairingRecord(
            deviceUDID: record.deviceUDID,
            deviceName: record.deviceName,
            identityKind: .deviceIdentifier,
            format: .remotePairing,
            payload: Data([9, 8, 7])
        )

        vault.failNextTrustWrite = true
        XCTAssertThrowsError(
            try store.stage(pairingRecord: replacementRecord, trustPin: replacementPin)
        )
        XCTAssertEqual(try store.loadPairingRecord(deviceUDID: record.deviceUDID), record)
        XCTAssertEqual(try store.loadTrustPin(deviceUDID: record.deviceUDID), oldPin)
    }

    func testFailedTrustPinRemovalRestoresPreviousCredentialPair() throws {
        let vault = FailOnceTrustWriteVault()
        let store = try RemotePairingSharedCredentialStore(vault: vault)
        let (record, pin) = try fixture()
        try store.stage(pairingRecord: record, trustPin: pin)

        vault.failNextTrustDelete = true
        XCTAssertThrowsError(try store.remove(deviceUDID: record.deviceUDID))
        XCTAssertEqual(try store.loadPairingRecord(deviceUDID: record.deviceUDID), record)
        XCTAssertEqual(try store.loadTrustPin(deviceUDID: record.deviceUDID), pin)
    }
    private final class FailOnceTrustWriteVault: CredentialVault, @unchecked Sendable {
        private let backing = InMemoryCredentialVault()
        var failNextTrustWrite = false
        var failNextTrustDelete = false

        func store(_ secret: Data, forKey key: String) throws {
            if failNextTrustWrite && key.hasPrefix("app.kagistore.remote-pairing.peer-trust.") {
                failNextTrustWrite = false
                throw VaultError.accessDenied
            }
            try backing.store(secret, forKey: key)
        }

        func read(forKey key: String) throws -> Data {
            try backing.read(forKey: key)
        }

        func delete(forKey key: String) throws {
            if failNextTrustDelete && key.hasPrefix("app.kagistore.remote-pairing.peer-trust.") {
                failNextTrustDelete = false
                throw VaultError.accessDenied
            }
            try backing.delete(forKey: key)
        }

        func contains(_ key: String) -> Bool {
            backing.contains(key)
        }
    }


    func testStageRejectsPeerKeySubstitutionForTheSameAccountIdentifier() throws {
        let host = Curve25519.Signing.PrivateKey()
        let pairedPeer = Curve25519.Signing.PrivateKey()
        let substitutedPeer = Curve25519.Signing.PrivateKey()
        let payload = try PropertyListSerialization.data(
            fromPropertyList: [
                "identifier": "HOST-ID",
                "public_key": host.publicKey.rawRepresentation,
                "private_key": host.rawRepresentation,
                "peer_udid": "00008110-001234567890001E",
                "peer_identifier": "peer.test",
                "peer_public_key": pairedPeer.publicKey.rawRepresentation,
                "peer_alt_irk": Data(repeating: 0x42, count: 16),
            ] as [String: Any],
            format: .binary,
            options: 0
        )
        let record = try PairingRecord.importPlist(payload)
        let substitutedKey = substitutedPeer.publicKey.rawRepresentation
        let pin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: record.deviceUDID,
            peerIdentifier: "peer.test",
            publicKey: substitutedKey,
            typedFingerprint: try RemotePairingPeerTrustPin.fingerprint(for: substitutedKey)
        )
        let store = try RemotePairingSharedCredentialStore(vault: InMemoryCredentialVault())

        XCTAssertThrowsError(try store.stage(pairingRecord: record, trustPin: pin))
    }
}
