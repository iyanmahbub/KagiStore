//
//  DeviceDiagnosticsSnapshotTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class DeviceDiagnosticsSnapshotTests: XCTestCase {
    func testPublicSnapshotContainsUsableNonIdentifyingValues() {
        let snapshot = DeviceDiagnosticsSnapshot.current()

        XCTAssertFalse(snapshot.hardwareIdentifier.isEmpty)
        XCTAssertFalse(snapshot.processArchitecture.isEmpty)
        XCTAssertFalse(snapshot.operatingSystem.isEmpty)
        XCTAssertGreaterThan(snapshot.processorCount, 0)
        XCTAssertGreaterThan(snapshot.physicalMemoryBytes, 0)
        XCTAssertFalse(snapshot.hardwareIdentifier.localizedCaseInsensitiveContains("udid"))
        XCTAssertFalse(snapshot.hardwareIdentifier.localizedCaseInsensitiveContains("serial"))
    }

    func testSnapshotValueEquality() {
        let first = DeviceDiagnosticsSnapshot(
            hardwareIdentifier: "iPhone16,1", processArchitecture: "arm64",
            operatingSystem: "Version 18.0", processorCount: 6,
            physicalMemoryBytes: 8_000_000_000)
        let second = DeviceDiagnosticsSnapshot(
            hardwareIdentifier: "iPhone16,1", processArchitecture: "arm64",
            operatingSystem: "Version 18.0", processorCount: 6,
            physicalMemoryBytes: 8_000_000_000)
        XCTAssertEqual(first, second)
    }
}
