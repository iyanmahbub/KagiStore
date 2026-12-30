import CryptoKit
import XCTest
@testable import KagiStoreKit

final class RemotePairingSharedCredentialStoreTests: XCTestCase {
    private func fixture() throws -> (PairingRecord, RemotePairingPeerTrustPin) {
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let fingerprint = try RemotePairingPeerTrustPin.fingerprint(for: key)
        let record = PairingRecord(
            deviceUDID: "00008110-001234567890001E",
            deviceName: "Test iPhone",
            identityKind: .deviceIdentifier,
            format: .remotePairing,
            payload: Data([1, 2, 3])
        )
        let pin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: record.deviceUDID,
            peerIdentifier: "peer.test",
            publicKey: key,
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
        XCTAssertEqual(
            try store.trustStore().credential(
                for: record
            ).peerIdentifier,
            pin.peerIdentifier
        )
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
}
