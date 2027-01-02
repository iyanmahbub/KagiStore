//
//  DeviceInstallEvidenceTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class DeviceInstallEvidenceTests: XCTestCase {
    private func record(
        _ identifier: String = "com.example.app", version: String = "1.0"
    ) -> DeviceAppRecord {
        DeviceAppRecord(bundleIdentifier: identifier, name: "Example", versionString: version)
    }

    func testADeviceRecordIsEvidenceOfPresence() {
        let report = DeviceInstallEvidence.report(for: "com.example.app", in: [record()])
        XCTAssertTrue(report.isInstalled)
        XCTAssertEqual(report.state, .installed)
    }

    func testANonSideloadedRecordIsNotInstallationEvidence() {
        let appStoreRecord = DeviceAppRecord(
            bundleIdentifier: "com.example.app", name: "Example",
            versionString: "8.0", isSideloaded: false)
        XCTAssertNil(DeviceInstallEvidence.evidence(for: appStoreRecord))
        XCTAssertFalse(
            DeviceInstallEvidence.report(
                for: "com.example.app", in: [appStoreRecord]
            ).isInstalled)
    }

    func testANonSideloadedDuplicateDoesNotMaskSideloadedEvidence() {
        let appStoreRecord = DeviceAppRecord(
            bundleIdentifier: "com.example.app", name: "Example",
            versionString: "8.0", isSideloaded: false)
        let sideloaded = record(version: "2.0")
        let evidence = DeviceInstallEvidence.evidence(in: [appStoreRecord, sideloaded])
        guard case .deviceReported(_, let version)? = evidence["com.example.app"] else {
            return XCTFail("the sideloaded record should establish presence")
        }
        XCTAssertEqual(version, "2.0")
    }

    func testAnAbsentRecordIsNotEvidenceOfAbsence() {
        let report = DeviceInstallEvidence.report(for: "com.other.app", in: [record()])
        XCTAssertFalse(report.isInstalled)
        XCTAssertEqual(report.state, .planned)
    }

    func testARecordWithoutAVersionIsNotEvidence() {
        XCTAssertNil(DeviceInstallEvidence.evidence(for: record(version: "  ")))
        let report = DeviceInstallEvidence.report(
            for: "com.example.app", in: [record(version: "")])
        XCTAssertFalse(report.isInstalled)
    }

    func testARecordWithoutABundleIdentifierIsNotEvidence() {
        XCTAssertNil(DeviceInstallEvidence.evidence(for: record("")))
        XCTAssertNil(DeviceInstallEvidence.evidence(for: record("example")))
    }

    func testAStaleVersionIsPresenceNotCurrency() throws {
        let evidence = try XCTUnwrap(DeviceInstallEvidence.evidence(for: record(version: "1.0")))
        XCTAssertFalse(DeviceInstallEvidence.isCurrent(evidence, expectingVersion: "2.0"))
        XCTAssertTrue(DeviceInstallEvidence.isCurrent(evidence, expectingVersion: "1.0"))
    }

    func testPreparedAndHandedOffAreNeverCurrent() {
        XCTAssertFalse(
            DeviceInstallEvidence.isCurrent(
                .prepared(URL(fileURLWithPath: "/tmp/a.ipa")), expectingVersion: "1.0"))
        XCTAssertFalse(
            DeviceInstallEvidence.isCurrent(.handedOff(.shareSheet), expectingVersion: "1.0"))
    }

    func testDuplicatesKeepTheFirstRecord() {
        let evidence = DeviceInstallEvidence.evidence(in: [
            record(version: "1.0"), record(version: "2.0"),
        ])
        guard case .deviceReported(_, let version)? = evidence["com.example.app"] else {
            return XCTFail("expected device evidence")
        }
        XCTAssertEqual(version, "1.0")
    }

    func testReportsCoverEveryUsableRecord() {
        let reports = DeviceInstallEvidence.reports(in: [
            record("com.example.one"), record("com.example.two", version: ""),
        ])
        XCTAssertEqual(reports.count, 1)
        XCTAssertTrue(reports["com.example.one"]?.isInstalled == true)
    }
}
