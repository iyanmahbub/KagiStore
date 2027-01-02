//
//  RemotePairingDeviceSessionBootstrapTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import Network
import XCTest
@testable import KagiStoreKit

final class RemotePairingDeviceSessionBootstrapTests: XCTestCase {

    func testBootstrapMatchesOpaqueBonjourIdentifierThroughPeerAltIRKAuthTag() throws {
        let fixture = try makeFixture(
            serviceName: "A display name unrelated to the peer account identifier",
            advertisementIdentifier: "opaque-bonjour-txt-identifier"
        )

        XCTAssertNotEqual(
            fixture.discovered.advertisementIdentifier,
            fixture.pin.peerIdentifier
        )
        XCTAssertTrue(fixture.discovered.matchesPairingRecord(fixture.record))
        XCTAssertNoThrow(
            try RemotePairingDeviceSessionBootstrap.validateDiscoveredPeerIdentity(
                fixture.discovered,
                pairingRecord: fixture.record,
                trustPin: fixture.pin
            )
        )
    }

    func testBootstrapRejectsAServiceWithAnIncorrectAuthTagEvenWhenItsNameMatches() throws {
        let fixture = try makeFixture(serviceName: "My iPhone")
        let forged = DiscoveredDevice(
            id: "My iPhone|_remotepairing._tcp|local.",
            serviceName: "My iPhone",
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.",
            peerIdentifier: fixture.pin.peerIdentifier,
            advertisementIdentifier: "attacker-controlled-identifier",
            advertisementAuthTag: fixture.discovered.advertisementAuthTag
        )

        XCTAssertFalse(forged.matchesPairingRecord(fixture.record))
        XCTAssertThrowsError(
            try RemotePairingDeviceSessionBootstrap.validateDiscoveredPeerIdentity(
                forged,
                pairingRecord: fixture.record,
                trustPin: fixture.pin
            )
        )
    }

    func testBootstrapRejectsTrustPinForAnotherPairSetupPeer() throws {
        let fixture = try makeFixture()
        let otherKey = Curve25519.Signing.PrivateKey()
        let otherFingerprint = try RemotePairingPeerTrustPin.fingerprint(
            for: otherKey.publicKey.rawRepresentation
        )
        let wrongPin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: fixture.record.deviceUDID,
            peerIdentifier: "different-peer-account",
            publicKey: otherKey.publicKey.rawRepresentation,
            typedFingerprint: otherFingerprint
        )

        XCTAssertThrowsError(
            try RemotePairingDeviceSessionBootstrap.validateDiscoveredPeerIdentity(
                fixture.discovered,
                pairingRecord: fixture.record,
                trustPin: wrongPin
            )
        )
    }

    func testOuterCarrierIPv6AddressIsNormalizedWithoutScope() throws {
        let address = try XCTUnwrap(IPv6Address("fe80::1234"))
        let host = NWEndpoint.Host.ipv6(address)
        XCTAssertEqual(
            RemotePairingDeviceSessionBootstrap.outerCarrierIPv6Address(from: host),
            "fe80::1234")
    }

    func testIPv4OuterCarrierDoesNotAddIPv6Exclusion() throws {
        let address = try XCTUnwrap(IPv4Address("192.0.2.10"))
        let host = NWEndpoint.Host.ipv4(address)
        XCTAssertNil(
            RemotePairingDeviceSessionBootstrap.outerCarrierIPv6Address(from: host))
    }

    private func makeFixture(
        serviceName: String = "Nearby iPhone",
        advertisementIdentifier: String = "opaque-peer-advertisement-id"
    ) throws -> (
        record: PairingRecord,
        pin: RemotePairingPeerTrustPin,
        discovered: DiscoveredDevice
    ) {
        let hostKey = Curve25519.Signing.PrivateKey()
        let peerKey = Curve25519.Signing.PrivateKey()
        let peerAltIRK = Data((0..<16).map { UInt8($0 + 1) })
        let peerIdentifier = "pair-setup-peer-account"
        let payload = try PropertyListSerialization.data(
            fromPropertyList: [
                "identifier": "local-host-identifier",
                "public_key": hostKey.publicKey.rawRepresentation,
                "private_key": hostKey.rawRepresentation,
                "alt_irk": Data(repeating: 0xA1, count: 16),
                "peer_alt_irk": peerAltIRK,
                "peer_identifier": peerIdentifier,
                "peer_udid": "device-udid",
                "peer_name": "Nearby iPhone",
            ] as [String: Any],
            format: .binary,
            options: 0
        )
        let record = try PairingRecord.importPlist(payload)
        let peerPublicKey = peerKey.publicKey.rawRepresentation
        let fingerprint = try RemotePairingPeerTrustPin.fingerprint(for: peerPublicKey)
        let pin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: record.deviceUDID,
            peerIdentifier: peerIdentifier,
            publicKey: peerPublicKey,
            typedFingerprint: fingerprint
        )

        let hasher = try SipHash24(key: Array(peerAltIRK))
        let digest = SipHash24.bytes(of: hasher.hash(Array(advertisementIdentifier.utf8)))
        let authTag = Data(digest.prefix(6).reversed()).base64EncodedString()
        let discovered = DiscoveredDevice(
            id: "\(serviceName)|_remotepairing._tcp|local.",
            serviceName: serviceName,
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.",
            peerIdentifier: advertisementIdentifier,
            advertisementIdentifier: advertisementIdentifier,
            advertisementAuthTag: authTag
        )
        return (record, pin, discovered)
    }
}
