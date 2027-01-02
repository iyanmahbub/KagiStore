//
//  DeviceInstallVerificationTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import XCTest
@testable import KagiStoreKit

final class DeviceInstallVerificationTests: XCTestCase {
    private let device = "device-123"
    private let bundle = "com.example.app"

    private func listing(
        deviceUDID: String = "device-123",
        completeness: DeviceListingCompleteness = .complete,
        apps: [DeviceAppRecord] = [
            DeviceAppRecord(
                bundleIdentifier: "com.example.app",
                name: "Example",
                versionString: "2.4",
                buildVersion: "204",
                isSideloaded: true)
        ]
    ) -> DeviceAppListing {
        .listed(
            DeviceListingPage(
                provenance: DeviceListingProvenance(
                    deviceUDID: deviceUDID,
                    completeness: completeness),
                apps: apps))
    }

    func testVerifiesExactBundleAndVersionOnExpectedDevice() throws {
        let result = try DeviceInstallVerification.verify(
            listing: listing(),
            deviceUDID: device,
            bundleIdentifier: bundle,
            expectedVersion: "2.4")
        XCTAssertEqual(result.bundleIdentifier, bundle)
        XCTAssertEqual(result.versionString, "2.4")
    }

    func testRejectsListingFromAnotherDevice() {
        XCTAssertThrowsError(
            try DeviceInstallVerification.verify(
                listing: listing(deviceUDID: "other-device"),
                deviceUDID: device,
                bundleIdentifier: bundle)
        ) {
            XCTAssertEqual(
                $0 as? DeviceInstallVerification.VerificationError,
                .wrongDevice)
        }
    }

    func testRejectsIncompleteListing() {
        XCTAssertThrowsError(
            try DeviceInstallVerification.verify(
                listing: listing(completeness: .incomplete(reason: "truncated")),
                deviceUDID: device,
                bundleIdentifier: bundle)
        ) {
            XCTAssertEqual(
                $0 as? DeviceInstallVerification.VerificationError,
                .incompleteListing)
        }
    }

    func testRejectsMissingApplication() {
        XCTAssertThrowsError(
            try DeviceInstallVerification.verify(
                listing: listing(apps: []),
                deviceUDID: device,
                bundleIdentifier: bundle)
        ) {
            XCTAssertEqual(
                $0 as? DeviceInstallVerification.VerificationError,
                .applicationNotFound(bundle))
        }
    }

    func testVerifiesExactBuildVersion() throws {
        let result = try DeviceInstallVerification.verify(
            listing: listing(),
            deviceUDID: device,
            bundleIdentifier: bundle,
            expectedVersion: "2.4",
            expectedBuildVersion: "204")
        XCTAssertEqual(result.buildVersion, "204")
    }

    func testRejectsBuildVersionMismatch() {
        XCTAssertThrowsError(
            try DeviceInstallVerification.verify(
                listing: listing(),
                deviceUDID: device,
                bundleIdentifier: bundle,
                expectedBuildVersion: "205")
        ) {
            XCTAssertEqual(
                $0 as? DeviceInstallVerification.VerificationError,
                .buildVersionMismatch(expected: "205", actual: "204"))
        }
    }

    func testRejectsUnavailableBuildVersion() {
        let noBuild = listing(apps: [
            DeviceAppRecord(
                bundleIdentifier: bundle, name: "Example",
                versionString: "2.4", buildVersion: nil)
        ])
        XCTAssertThrowsError(
            try DeviceInstallVerification.verify(
                listing: noBuild,
                deviceUDID: device,
                bundleIdentifier: bundle,
                expectedBuildVersion: "204")
        ) {
            XCTAssertEqual(
                $0 as? DeviceInstallVerification.VerificationError,
                .buildVersionUnavailable)
        }
    }

    func testRejectsVersionMismatch() {
        XCTAssertThrowsError(
            try DeviceInstallVerification.verify(
                listing: listing(),
                deviceUDID: device,
                bundleIdentifier: bundle,
                expectedVersion: "2.5")
        ) {
            XCTAssertEqual(
                $0 as? DeviceInstallVerification.VerificationError,
                .versionMismatch(expected: "2.5", actual: "2.4"))
        }
    }

    func testUnavailableListingIsNotTreatedAsEmptyOrSuccessful() {
        let unavailable = DeviceAppListing.unavailable(
            .timedOut, deviceUDID: device, at: Date())
        XCTAssertThrowsError(
            try DeviceInstallVerification.verify(
                listing: unavailable,
                deviceUDID: device,
                bundleIdentifier: bundle)
        ) {
            XCTAssertEqual(
                $0 as? DeviceInstallVerification.VerificationError,
                .listingUnavailable(.timedOut))
        }
    }
}
