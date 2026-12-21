//
//  DeviceDiscoveryTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Pairing record formats and typed pairing failures.
final class DeviceDiscoveryTests: XCTestCase {
    func testPairingFormatsAreDistinct() {
        XCTAssertEqual(PairingRecord.Format.lockdown.rawValue, "lockdown")
        XCTAssertEqual(
            PairingRecord.Format.remotePairing.rawValue,
            "remotePairing")
        XCTAssertNotEqual(
            PairingRecord.Format.lockdown,
            PairingRecord.Format.remotePairing)
    }

    func testPairingErrorsCarryContext() {
        let error = PairingRecord.PairingError.missingField("HostID")
        XCTAssertEqual(
            error,
            PairingRecord.PairingError.missingField("HostID"))
        XCTAssertNotEqual(
            error,
            PairingRecord.PairingError.unreadable("x"))
    }
}
