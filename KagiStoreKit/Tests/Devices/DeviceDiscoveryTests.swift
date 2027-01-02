//
//  DeviceDiscoveryTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class DeviceDiscoveryTests: XCTestCase {
    func testCurrentBonjourSnapshotRemovesDisappearedAdvertisements() {
        let first = DiscoveredDevice(
            id: "one", serviceName: "Phone One",
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.")
        let stale = DiscoveredDevice(
            id: "stale", serviceName: "Old Phone",
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.")
        let remaining = DiscoveredDevice(
            id: "one", serviceName: "Phone One",
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.")

        let snapshot = DeviceDiscoverySnapshot.replacing(
            [first.id: first, stale.id: stale], with: [remaining])

        XCTAssertEqual(Set(snapshot.keys), Set(["one"]))
        XCTAssertEqual(snapshot["one"]?.trust, .unverified)
    }


    func testDiscoveryCarriesTXTIdentifierSeparatelyFromServiceName() {
        let device = DiscoveredDevice(
            id: "friendly-name|_remotepairing._tcp|local.",
            serviceName: "Friendly Name",
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.",
            peerIdentifier: "A0B1C2D3-E4F5-4678-9012-3456789ABCDE")

        XCTAssertEqual(
            device.peerIdentifier,
            "A0B1C2D3-E4F5-4678-9012-3456789ABCDE")
        XCTAssertEqual(device.serviceName, "Friendly Name")
        XCTAssertEqual(device.trust, .unverified)
    }

    func testDiscoveryNeverUsesServiceNameAsPeerIdentity() {
        let device = DiscoveredDevice(
            id: "A0B1C2D3-E4F5-4678-9012-3456789ABCDE|_remotepairing._tcp|local.",
            serviceName: "A0B1C2D3-E4F5-4678-9012-3456789ABCDE",
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.")

        XCTAssertNil(device.peerIdentifier)
    }

    func testBonjourServiceIdentityNeverPromotesAdvertisementToTrustedDevice() {
        let device = DiscoveredDevice(
            id: "advertisement", serviceName: "Nearby",
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.")
        XCTAssertEqual(device.trust, .unverified)
    }
}
