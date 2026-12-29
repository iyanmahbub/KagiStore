//
//  ProvisioningProfileCleanerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

final class ProvisioningProfileCleanerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let cleaner = ProvisioningProfileCleaner()

    private func candidate(
        _ uuid: String,
        app: String,
        name: String = "Profile",
        days: Double,
        managed: Bool = true
    ) -> ProvisioningProfileCleaner.Candidate {
        ProvisioningProfileCleaner.Candidate(
            uuid: uuid,
            name: name,
            appID: app,
            expirationDate: now.addingTimeInterval(days * 86_400),
            isManagedHere: managed)
    }

    func testAValidCurrentProfileIsKept() {
        let report = cleaner.plan(
            candidates: [candidate("A", app: "com.example.app", days: 30)],
            installedAppIDs: ["com.example.app"],
            now: now)
        XCTAssertEqual(report.kept.count, 1)
        XCTAssertEqual(report.removals.count, 0)
        XCTAssertEqual(report.kept.first?.verdict, .keep(.current))
        XCTAssertTrue(report.summary.contains("worth keeping"))
    }

    func testAnExpiredProfileIsRemovedEvenWhenItIsTheOnlyOne() {
        let report = cleaner.plan(
            candidates: [candidate("A", app: "com.example.app", days: -1)],
            installedAppIDs: ["com.example.app"],
            now: now)
        XCTAssertEqual(report.removals.first?.verdict, .remove(.expired))
        XCTAssertEqual(report.summary, "Remove 1 of 1 profiles: 1 expired.")
    }

    func testARenewedCertificateLeavesTheOlderProfileSuperseded() {
        let report = cleaner.plan(
            candidates: [
                candidate("OLD", app: "com.example.app", days: 5),
                candidate("NEW", app: "com.example.app", days: 300),
            ],
            installedAppIDs: ["com.example.app"],
            now: now)
        XCTAssertEqual(report.removals.map(\.candidate.uuid), ["OLD"])
        XCTAssertEqual(report.removals.first?.verdict, .remove(.superseded))
        XCTAssertEqual(report.kept.map(\.candidate.uuid), ["NEW"])
    }

    func testAUnexpiredExpiryTieIsBrokenDeterministically() {
        let first = cleaner.plan(
            candidates: [
                candidate("AAA", app: "com.example.app", days: 30),
                candidate("ZZZ", app: "com.example.app", days: 30),
            ],
            installedAppIDs: ["com.example.app"],
            now: now)
        let reversed = cleaner.plan(
            candidates: [
                candidate("ZZZ", app: "com.example.app", days: 30),
                candidate("AAA", app: "com.example.app", days: 30),
            ],
            installedAppIDs: ["com.example.app"],
            now: now)
        XCTAssertEqual(first.kept.map(\.candidate.uuid), ["ZZZ"])
        XCTAssertEqual(reversed.kept.map(\.candidate.uuid), ["ZZZ"])
    }

    func testAProfileForADeletedAppIsOrphaned() {
        let report = cleaner.plan(
            candidates: [candidate("A", app: "com.example.gone", days: 30)],
            installedAppIDs: ["com.example.app"],
            now: now)
        XCTAssertEqual(report.removals.first?.verdict, .remove(.orphaned))
    }

    func testProfilesThisInstallDidNotWriteAreNeverRemoved() {
        let report = cleaner.plan(
            candidates: [
                candidate("MDM", app: "com.example.gone", days: -400, managed: false),
                candidate("OTHER-TOOL", app: "com.example.app", days: -1, managed: false),
            ],
            installedAppIDs: [],
            now: now)
        XCTAssertTrue(report.removals.isEmpty)
        XCTAssertEqual(report.kept.map(\.verdict), [.keep(.notManagedHere), .keep(.notManagedHere)])
    }

    func testTheLedgerKeepsOneWinnerPerBundleAcrossManyProfiles() {
        let report = cleaner.plan(
            candidates: [
                candidate("A", app: "com.one", days: -2),
                candidate("B", app: "com.one", days: 1),
                candidate("C", app: "com.one", days: 90),
                candidate("D", app: "com.two", days: 90),
                candidate("E", app: "com.two", days: 91),
            ],
            installedAppIDs: ["com.one", "com.two"],
            now: now)
        XCTAssertEqual(report.kept.map(\.candidate.uuid).sorted(), ["C", "E"])
        XCTAssertEqual(report.removals.count, 3)
        XCTAssertEqual(report.summary, "Remove 3 of 5 profiles: 1 expired, 2 superseded.")
    }

    func testAnEmptyDeviceSaysSoInsteadOfOfferingAClean() {
        let report = cleaner.plan(candidates: [], installedAppIDs: [], now: now)
        XCTAssertEqual(report.summary, "There are no provisioning profiles on this device.")
    }

    func testReportingCanBeSplitByReasonForAPartialClean() {
        let report = cleaner.plan(
            candidates: [
                candidate("A", app: "com.one", days: -1),
                candidate("B", app: "com.one", days: 10),
                candidate("C", app: "com.one", days: 20),
                candidate("D", app: "com.gone", days: 30),
            ],
            installedAppIDs: ["com.one"],
            now: now)
        XCTAssertEqual(report.removals(.expired).map(\.candidate.uuid), ["A"])
        XCTAssertEqual(report.removals(.superseded).map(\.candidate.uuid), ["B"])
        XCTAssertEqual(report.removals(.orphaned).map(\.candidate.uuid), ["D"])
    }
}
