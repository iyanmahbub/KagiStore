//
//  InstallReadinessTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// The pre-install arithmetic: storage headroom, the OS floor, and App ID slots.
final class InstallReadinessTests: XCTestCase {
    // MARK: - Storage

    func testRequiredSpaceIsTwoAndAHalfTimesThePackage() {
        XCTAssertEqual(InstallReadiness.requiredFreeBytes(packageBytes: 100_000_000), 250_000_000)
        // Rounds up, never down: a shortfall of one byte is still a shortfall.
        XCTAssertEqual(InstallReadiness.requiredFreeBytes(packageBytes: 3), 8)
        XCTAssertEqual(InstallReadiness.requiredFreeBytes(packageBytes: 0), 0)
    }

    func testStorageVerdictBands() {
        let package: Int64 = 100_000_000
        XCTAssertEqual(
            InstallReadiness.storageVerdict(freeBytes: 250_000_000, packageBytes: package),
            .sufficient)
        XCTAssertEqual(
            InstallReadiness.storageVerdict(freeBytes: 249_999_999, packageBytes: package),
            .warning)
        // 1.25× is the critical floor: exactly at it is still a warning.
        XCTAssertEqual(
            InstallReadiness.storageVerdict(freeBytes: 125_000_000, packageBytes: package),
            .warning)
        XCTAssertEqual(
            InstallReadiness.storageVerdict(freeBytes: 124_999_999, packageBytes: package),
            .critical)
        XCTAssertEqual(
            InstallReadiness.storageVerdict(freeBytes: 0, packageBytes: package), .critical)
    }

    func testShortfallNamesTheGapAndOnlyWhenThereIsOne() {
        XCTAssertNil(InstallReadiness.shortfall(freeBytes: 300, packageBytes: 100))
        XCTAssertEqual(InstallReadiness.shortfall(freeBytes: 100, packageBytes: 100), 150)
        XCTAssertEqual(InstallReadiness.shortfall(freeBytes: -5, packageBytes: 100), 255)
    }

    // MARK: - OS floor

    func testOSComparison() {
        XCTAssertEqual(
            InstallReadiness.osVerdict(packageMinimum: "16.4", deviceVersion: "17.2"),
            .compatible)
        XCTAssertEqual(
            InstallReadiness.osVerdict(packageMinimum: "17.2", deviceVersion: "17.2"),
            .compatible)
        XCTAssertEqual(
            InstallReadiness.osVerdict(packageMinimum: "17.2.1", deviceVersion: "17.2"),
            .tooNew(packageMinimum: "17.2.1", deviceVersion: "17.2"))
        XCTAssertEqual(
            InstallReadiness.osVerdict(packageMinimum: "18.0", deviceVersion: "17.9.9"),
            .tooNew(packageMinimum: "18.0", deviceVersion: "17.9.9"))
        // An absent or unreadable floor is not a failure: the package has not said.
        XCTAssertEqual(
            InstallReadiness.osVerdict(packageMinimum: nil, deviceVersion: "17.2"), .undeclared)
        XCTAssertEqual(
            InstallReadiness.osVerdict(packageMinimum: "  ", deviceVersion: "17.2"), .undeclared)
        XCTAssertEqual(
            InstallReadiness.osVerdict(packageMinimum: "latest", deviceVersion: "17.2"),
            .undeclared)
    }

    func testPatchWritesTheDeviceVersion() {
        XCTAssertEqual(InstallReadiness.patchedMinimumOS(deviceVersion: "17.2"), "17.2.0")
        XCTAssertEqual(InstallReadiness.patchedMinimumOS(deviceVersion: "16.4.1"), "16.4.1")
        XCTAssertNil(InstallReadiness.patchedMinimumOS(deviceVersion: "unknown"))
    }

    // MARK: - App ID slots

    private func status(used: Int) -> AppleIDAppIDUsageLedger.Status {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let dates = (0..<used).map { now.addingTimeInterval(TimeInterval(-$0 * 60)) }
        return AppleIDAppIDUsageLedger.Status(
            recentCreationDates: dates, weeklyLimit: AppleIDAppIDUsageLedger.weeklyLimit)
    }

    func testPlanCountsTheMainAppAndEachExtension() {
        let plan = WeeklyAppIDPlan.plan(
            bundleIdentifier: "com.example.app",
            embeddedExtensionIdentifiers: [
                "com.example.app.widget", "com.example.app.share", "com.example.app.widget",
            ],
            alreadyCreatedIdentifiers: [],
            status: status(used: 7))
        XCTAssertEqual(plan.required, 3)
        XCTAssertEqual(plan.remaining, 3)
        XCTAssertTrue(plan.fits)
        XCTAssertEqual(plan.remainingAfterInstall, 0)
        XCTAssertEqual(plan.summary, "Uses 3 of 3 remaining App IDs.")
    }

    func testAlreadyCreatedIdentifiersCostNoSlot() {
        let plan = WeeklyAppIDPlan.plan(
            bundleIdentifier: "com.example.app",
            embeddedExtensionIdentifiers: ["com.example.app.widget"],
            alreadyCreatedIdentifiers: ["com.example.app"],
            status: status(used: 9))
        XCTAssertEqual(plan.required, 1)
        XCTAssertTrue(plan.fits)
        XCTAssertEqual(plan.remainingAfterInstall, 0)
    }

    func testAFullWeekCanBeRescuedByDroppingExtensions() {
        let plan = WeeklyAppIDPlan.plan(
            bundleIdentifier: "com.example.app",
            embeddedExtensionIdentifiers: ["com.example.app.widget", "com.example.app.share"],
            alreadyCreatedIdentifiers: [],
            status: status(used: 9))
        XCTAssertEqual(plan.required, 3)
        XCTAssertEqual(plan.remaining, 1)
        XCTAssertFalse(plan.fits)
        XCTAssertTrue(plan.fitsWithoutExtensions)
        XCTAssertEqual(plan.extensionsSaved, 2)
        XCTAssertEqual(
            plan.detailedSummary,
            "This install needs 3 App ID(s) and only 1 remain this week.")
    }

    func testNoExtensionsToDropWhenEvenTheMainAppDoesNotFit() {
        let plan = WeeklyAppIDPlan.plan(
            bundleIdentifier: "com.example.app",
            alreadyCreatedIdentifiers: [],
            status: status(used: 10))
        XCTAssertEqual(plan.remaining, 0)
        XCTAssertFalse(plan.fits)
        XCTAssertFalse(plan.fitsWithoutExtensions)
        XCTAssertEqual(plan.extensionsSaved, 0)
    }
}
