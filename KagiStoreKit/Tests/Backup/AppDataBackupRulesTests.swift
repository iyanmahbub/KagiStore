//
//  AppDataBackupRulesTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

final class AppDataBackupRulesTests: XCTestCase {
    func testNormaliseRejectsEscapesAndAcceptsCleanPaths() {
        XCTAssertNil(AppDataBackupRules.normalise(""))
        XCTAssertNil(AppDataBackupRules.normalise("/Documents"))
        XCTAssertNil(AppDataBackupRules.normalise("../Documents"))
        XCTAssertNil(AppDataBackupRules.normalise("Documents/../Library"))
        XCTAssertNil(AppDataBackupRules.normalise("Documents/./x"))
        XCTAssertNil(AppDataBackupRules.normalise("Documents//x"))
        XCTAssertNil(AppDataBackupRules.normalise("Documents\\x"))
        XCTAssertNil(AppDataBackupRules.normalise("Documents/\u{0}x"))
        XCTAssertEqual(
            AppDataBackupRules.normalise("Library/Application Support/x.db"),
            "Library/Application Support/x.db")
    }

    func testIncludesHonoursAccessRoots() {
        XCTAssertTrue(AppDataBackupRules.includes("Documents/a", access: .documents))
        XCTAssertFalse(AppDataBackupRules.includes("Library/a", access: .documents))
        XCTAssertTrue(AppDataBackupRules.includes("Library/a", access: .full))
        XCTAssertFalse(AppDataBackupRules.includes("tmp/a", access: .full))
        XCTAssertTrue(AppDataBackupRules.includes("Documents", access: .documents))
    }

    func testSkippedFoldersAreNeverIncluded() {
        XCTAssertEqual(AppDataBackupRules.alwaysSkipped, ["Library/Caches", "Library/SplashBoard"])
        XCTAssertFalse(AppDataBackupRules.includes("Library/Caches/com.x", access: .full))
        XCTAssertFalse(AppDataBackupRules.includes("Library/SplashBoard/a.png", access: .full))
        XCTAssertTrue(AppDataBackupRules.isSkipped("Library/Caches/nested/blob"))
    }

    func testParentsAreOutermostFirst() {
        XCTAssertEqual(
            AppDataBackupRules.parents(of: "Library/Application Support/App/x.db"),
            ["Library", "Library/Application Support", "Library/Application Support/App"])
        XCTAssertEqual(AppDataBackupRules.parents(of: "Documents"), [])
        XCTAssertEqual(AppDataBackupRules.parents(of: "../x"), [])
    }

    func testPartitionReportsIncludedSkippedAndRejected() {
        let partition = AppDataBackupRules.partition(
            [
                "Documents/a", "Documents/a", "Library/b", "Library/Caches/c", "../escape",
                "/absolute", "Documents/d",
            ],
            access: .full)
        XCTAssertEqual(partition.included, ["Documents/a", "Library/b", "Documents/d"])
        XCTAssertEqual(partition.skipped, ["Library/Caches/c"])
        XCTAssertEqual(partition.rejected, ["../escape", "/absolute"])
        XCTAssertFalse(partition.isEmpty)
        XCTAssertTrue(AppDataBackupRules.partition(["Library/Caches/x"], access: .full).isEmpty)
    }

    func testPermittedAccessPrefersTheBroaderGrant() {
        XCTAssertEqual(
            AppDataAccess.permitted(getTaskAllow: true, fileSharingEnabled: true), .full)
        XCTAssertEqual(
            AppDataAccess.permitted(getTaskAllow: false, fileSharingEnabled: true), .documents)
        XCTAssertEqual(
            AppDataAccess.permitted(getTaskAllow: false, fileSharingEnabled: false), .documents)
        XCTAssertEqual(AppDataAccess.full.requirement, "get-task-allow")
        XCTAssertEqual(AppDataAccess.documents.requirement, "UIFileSharingEnabled")
    }

    func testFileNameSanitisesClipsAndKeepsTheTimestamp() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let utc = TimeZone(identifier: "UTC") ?? .current
        let name = AppDataBackupRules.fileName(appName: "My App: Deluxe/2", date: date, timeZone: utc)
        XCTAssertEqual(name, "My-App-Deluxe-2 2023-11-14 22.13.20.zip")
        XCTAssertEqual(
            AppDataBackupRules.fileName(appName: "   ", date: date, timeZone: utc).hasPrefix("App "),
            true)
    }

    func testSanitisedNameClippingKeepsTheTimestampRoom() {
        let long = String(repeating: "A", count: 200)
        XCTAssertEqual(AppDataBackupRules.sanitisedName(long).count, AppDataBackupRules.namePrefixLimit)
        XCTAssertEqual(AppDataBackupRules.sanitisedName("///"), "App")
        XCTAssertEqual(AppDataBackupRules.sanitisedName("A — B"), "A-B")
    }

    func testBackingUpAndFailedStatesKeepTheInstalledSlotCount() {
        XCTAssertTrue(AppDataArchive.State.backingUp.isUsingASlot)
        XCTAssertTrue(AppDataArchive.State.failed.isUsingASlot)
        XCTAssertFalse(AppDataArchive.State.offloaded.isUsingASlot)
        XCTAssertTrue(AppDataArchive.State.reactivating.isUsingASlot)
        XCTAssertTrue(AppDataArchive.State.restored.isUsingASlot)
    }

    func testManagerRefusesAnArchiveThatNamesAnUnsafePath() {
        var manager = AppDataArchiveManager(installedCount: 3)
        let archive = AppDataArchive(
            bundleIdentifier: "com.example.app",
            appName: "Example",
            archivePath: "/tmp/example.zip",
            createdAt: Date(),
            bytes: 1_024,
            access: .documents,
            includedPaths: ["Documents/a", "../../etc/passwd"])
        XCTAssertThrowsError(try manager.recordOffload(archive)) { error in
            let failure = error as? AppDataArchiveManager.Failure
            let named: String?
            switch failure {
            case .pathsOutsideBackupRoots(let paths): named = paths
            default: named = nil
            }
            XCTAssertNotNil(named)
            XCTAssertTrue(named?.contains("../../etc/passwd") == true)
        }
    }

    func testManagerRefusesAnArchiveThatWouldHoldOnlyCaches() {
        var manager = AppDataArchiveManager(installedCount: 3)
        let archive = AppDataArchive(
            bundleIdentifier: "com.example.app",
            appName: "Example",
            archivePath: "/tmp/example.zip",
            createdAt: Date(),
            bytes: 1_024,
            access: .full,
            includedPaths: ["Library/Caches/blob"])
        XCTAssertThrowsError(try manager.recordOffload(archive)) { error in
            XCTAssertEqual(
                error as? AppDataArchiveManager.Failure,
                .nothingToArchive("com.example.app"))
        }
    }

    func testManagerAcceptsACompliantArchiveAndKeepsTheManifest() throws {
        var manager = AppDataArchiveManager(installedCount: 3)
        let archive = AppDataArchive(
            bundleIdentifier: "com.example.app",
            appName: "Example",
            archivePath: "/tmp/example.zip",
            createdAt: Date(),
            bytes: 1_024,
            access: .full,
            includedPaths: ["Documents/a", "Library/Caches/b", "Library/Preferences/c.plist"])
        try manager.recordOffload(archive)
        XCTAssertEqual(manager.installedCount, 2)
        XCTAssertEqual(manager.archive(for: "com.example.app")?.includedPaths.count, 3)
        XCTAssertEqual(manager.archive(for: "com.example.app")?.access, .full)
        // An archive recorded before the rules existed carries no manifest and is
        // still accepted, so an old workspace does not become unreadable.
        var legacyManager = AppDataArchiveManager(installedCount: 2)
        let legacy = AppDataArchive(
            bundleIdentifier: "com.example.legacy", appName: "Legacy",
            archivePath: "/tmp/legacy.zip", createdAt: Date(), bytes: 42)
        XCTAssertNoThrow(try legacyManager.recordOffload(legacy))
        XCTAssertEqual(legacyManager.archive(for: "com.example.legacy")?.includedPaths, [])
        XCTAssertNil(legacyManager.archive(for: "com.example.legacy")?.access)
    }
}
