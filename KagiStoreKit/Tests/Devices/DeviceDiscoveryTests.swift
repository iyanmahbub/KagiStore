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

    func testBonjourServiceIdentityNeverPromotesAdvertisementToTrustedDevice() {
        let device = DiscoveredDevice(
            id: "advertisement", serviceName: "Nearby",
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.")
        XCTAssertEqual(device.trust, .unverified)
    }
}
