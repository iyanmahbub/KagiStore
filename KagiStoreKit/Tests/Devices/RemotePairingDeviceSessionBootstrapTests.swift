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

    func testBootstrapRequiresTheBonjourTXTIdentifierToMatchThePinnedPeer() throws {
        let peerIdentifier = "A0B1C2D3-E4F5-4678-9012-3456789ABCDE"
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation
        let fingerprint = try RemotePairingPeerTrustPin.fingerprint(for: publicKey)
        let pin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: "device-udid",
            peerIdentifier: peerIdentifier,
            publicKey: publicKey,
            typedFingerprint: fingerprint)
        let discovered = DiscoveredDevice(
            id: "Nearby|_remotepairing._tcp|local.",
            serviceName: "Nearby",
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.",
            peerIdentifier: peerIdentifier.lowercased())

        XCTAssertNoThrow(
            try RemotePairingDeviceSessionBootstrap.validateDiscoveredPeerIdentity(
                discovered, trustPin: pin))
    }

    func testBootstrapRejectsAServiceNameThatImpersonatesThePinnedIdentifier() throws {
        let peerIdentifier = "A0B1C2D3-E4F5-4678-9012-3456789ABCDE"
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation
        let fingerprint = try RemotePairingPeerTrustPin.fingerprint(for: publicKey)
        let pin = try RemotePairingPeerTrustPin.confirm(
            deviceUDID: "device-udid",
            peerIdentifier: peerIdentifier,
            publicKey: publicKey,
            typedFingerprint: fingerprint)
        let discovered = DiscoveredDevice(
            id: "A0B1C2D3-E4F5-4678-9012-3456789ABCDE|_remotepairing._tcp|local.",
            serviceName: peerIdentifier,
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.")

        XCTAssertThrowsError(
            try RemotePairingDeviceSessionBootstrap.validateDiscoveredPeerIdentity(
                discovered, trustPin: pin))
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
}
