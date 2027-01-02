//
//  RemotePairingIdentityPersistenceTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemotePairingIdentityPersistenceTests: XCTestCase {
    func testHostIdentityRoundTripsWithoutChangingPairVerifyOrBonjourCredentials() throws {
        let original = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore",
            model: "iPhone16,2")
        let bytes = try original.persistentRepresentation()
        let restored = try RemotePairingPairSetupHostIdentity(
            persistentRepresentation: bytes)

        XCTAssertEqual(restored, original)
        XCTAssertEqual(restored.pairableHostAuthTag, original.pairableHostAuthTag)
        XCTAssertEqual(restored.privateKeyData, original.privateKeyData)
        XCTAssertEqual(restored.altIRK, original.altIRK)
    }

    func testHostIdentityRejectsMalformedPersistedSecrets() throws {
        let invalid: [String: Any] = [
            "identifier": "host-id",
            "name": "KagiStore",
            "model": "iPhone16,2",
            "alt_irk": Data(repeating: 1, count: 15),
            "private_key": Data(repeating: 2, count: 32),
            "bluetooth_address": Data([0x02, 1, 2, 3, 4, 5]),
            "serial_number": "001122334455",
        ]
        let bytes = try PropertyListSerialization.data(
            fromPropertyList: invalid,
            format: .binary,
            options: 0)
        XCTAssertThrowsError(
            try RemotePairingPairSetupHostIdentity(persistentRepresentation: bytes))
    }

    func testPeerDiscoveryUsesAltIRKAndOpaqueTXTIdentifier() throws {
        let host = try RemotePairingPairSetupHostIdentity(
            name: "Peer",
            model: "iPhone16,2")
        let opaqueTXTIdentifier = "bonjour-service-token"
        let tag = try XCTUnwrap(host.pairableHostAuthTag)
        let device = DiscoveredDevice(
            id: "service",
            serviceName: "Peer",
            serviceType: "_remotepairing._tcp",
            domain: "local.",
            peerIdentifier: "remote-pairing-account-id",
            advertisementIdentifier: opaqueTXTIdentifier,
            advertisementAuthTag: tag)

        let matched = DeviceDiscoverySnapshot.matchingPeerAuthTag(
            altIRK: host.altIRK,
            in: [device])
        XCTAssertEqual(matched, [device])

        let wrongKey = Data(repeating: 0xA5, count: 16)
        XCTAssertTrue(
            DeviceDiscoverySnapshot.matchingPeerAuthTag(
                altIRK: wrongKey,
                in: [device]
            ).isEmpty)
    }

    func testPairingRecordExposesOnlyPeerAltIRKForPeerDiscovery() throws {
        let peerIRK = Data(repeating: 0x31, count: 16)
        let hostIRK = Data(repeating: 0x72, count: 16)
        let record = PairingRecord(
            deviceUDID: "DEVICE-UDID",
            deviceName: "Peer",
            format: .remotePairing,
            payload: try PropertyListSerialization.data(
                fromPropertyList: [
                    "identifier": "host-identifier",
                    "public_key": Data(repeating: 1, count: 32),
                    "private_key": Data(repeating: 2, count: 32),
                    "alt_irk": hostIRK,
                    "peer_alt_irk": peerIRK,
                    "peer_identifier": "peer-account-id",
                ],
                format: .binary,
                options: 0))

        XCTAssertEqual(record.remotePairingPeerAltIRK, peerIRK)
        XCTAssertEqual(record.remotePairingPeerIdentifier, "peer-account-id")
        XCTAssertNotEqual(record.remotePairingPeerAltIRK, hostIRK)
    }
}
