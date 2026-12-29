//
//  DeviceLinkTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class DeviceLinkTests: XCTestCase {
    func testTunnelAdapterFailsClosedWithoutARealTransport() async throws {
        let link = TunnelDeviceLink()
        let record = PairingRecord(
            deviceUDID: "DEVICE-1", deviceName: "Phone", payload: Data([1]))

        XCTAssertFalse(link.hasTransport)
        XCTAssertFalse(link.state.isReady)
        XCTAssertTrue(link.capabilities.isEmpty)
        do {
            try await link.connect(pairing: record)
            XCTFail("An unconfigured link must not authenticate")
        } catch DeviceLinkError.transportUnavailable {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertFalse(link.state.isReady)

        do {
            try await link.installPackage(at: URL(fileURLWithPath: "/tmp/app.ipa"))
            XCTFail("An unconfigured link must not claim an installation")
        } catch DeviceLinkError.unauthenticated {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testPairingIsRequiredBeforeTransportAvailabilityIsReported() async {
        let link = TunnelDeviceLink()
        do {
            try await link.connect(pairing: nil)
            XCTFail("A pairing record is required")
        } catch DeviceLinkError.pairingRequired {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testUnconfiguredAdapterCannotListAppsOrRenewProfiles() async {
        let link = TunnelDeviceLink()
        let listing = await link.installedApps()
        XCTAssertNil(listing.page, "No app listing is valid without an authenticated session")
        XCTAssertEqual(listing.unavailability, .unauthenticated)
        do {
            _ = try await link.renewProfile(bundleIdentifier: "com.example.app")
            XCTFail("Profile renewal requires an authenticated negotiated capability")
        } catch DeviceLinkError.unauthenticated {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertEqual(link.capabilities, [])
    }

    func testDiscoveryResultNeverConfersTrust() {
        let result = DiscoveredDevice(
            id: "service|_remotepairing._tcp|local.",
            serviceName: "Nearby device",
            serviceType: DeviceDiscoveryService.remotePairingServiceType,
            domain: "local.")
        XCTAssertEqual(result.trust, .unverified)
        XCTAssertEqual(result.serviceType, "_remotepairing._tcp")
    }
}
