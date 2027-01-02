//
//  RollbackAndCloneTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest

@testable import KagiStoreKit

/// The ported update-continuity pieces: the busy-service pause, the batch clone
/// plan, and the kept build an update replaces.
final class RollbackAndCloneTests: XCTestCase {
    // MARK: - Service-busy pause

    func testAPauseIsRecordedAndExpiresWithItsWindow() async {
        let cooldown = ServiceBusyCooldown(defaultDuration: 10)
        let now = Date()
        let deadline = await cooldown.pause(now: now)
        XCTAssertEqual(deadline.timeIntervalSince(now), 10, accuracy: 0.001)
        XCTAssertFalse(await cooldown.canAttempt(now: now))
        XCTAssertEqual(await cooldown.remaining(now: now), 10, accuracy: 0.001)
        XCTAssertTrue(await cooldown.canAttempt(now: now.addingTimeInterval(11)))
    }

    func testASecondAnswerNeverShortensThePause() async {
        let cooldown = ServiceBusyCooldown(defaultDuration: 600)
        let now = Date()
        _ = await cooldown.pause(requested: 60, now: now)
        let deadline = await cooldown.pause(requested: 5, now: now.addingTimeInterval(1))
        XCTAssertGreaterThanOrEqual(deadline.timeIntervalSince(now), 600)
    }

    func testRetryAfterIsClampedAndParsed() {
        XCTAssertEqual(ServiceBusyCooldown.retryAfterSeconds(from: "90"), 90)
        XCTAssertNil(ServiceBusyCooldown.retryAfterSeconds(from: "-1"))
        XCTAssertNil(ServiceBusyCooldown.retryAfterSeconds(from: "tomorrow"))
        let clamped = Date().addingTimeInterval(ServiceBusyCooldown.maximumHonouredDelay + 60)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let parsed = ServiceBusyCooldown.retryAfterSeconds(from: formatter.string(from: clamped))
        XCTAssertNotNil(parsed)
        XCTAssertLessThanOrEqual(parsed ?? .infinity, ServiceBusyCooldown.maximumHonouredDelay + 61)
    }

    func testResumeClearsThePause() async {
        let cooldown = ServiceBusyCooldown(defaultDuration: 600)
        _ = await cooldown.pause()
        await cooldown.resume()
        XCTAssertTrue(await cooldown.canStartNow())
    }

    // MARK: - Batch clone planning

    func testSuffixesAreSanitisedIntoBundleSafeTokens() {
        XCTAssertEqual(BatchCloner.sanitize(" Work / Test "), "work-test")
        XCTAssertEqual(BatchCloner.sanitize("---"), "")
        XCTAssertEqual(BatchCloner.sanitize("2"), "2")
    }

    func testABatchProducesOrderedUniqueIdentifiers() throws {
        let plans = try BatchCloner.plans(
            appName: "Reader",
            bundleIdentifier: "com.example.reader",
            baseSuffix: "work",
            count: 3)
        XCTAssertEqual(plans.map(\.suffix), ["work-1", "work-2", "work-3"])
        XCTAssertEqual(
            plans.map(\.bundleIdentifier),
            [
                "com.example.reader.clone.work-1",
                "com.example.reader.clone.work-2",
                "com.example.reader.clone.work-3",
            ])
        XCTAssertEqual(plans[0].displayName, "Reader (work-1)")
    }

    func testExistingSuffixesAreSkippedNotReused() throws {
        let plans = try BatchCloner.plans(
            appName: "Reader",
            bundleIdentifier: "com.example.reader",
            baseSuffix: "work",
            count: 2,
            existingSuffixes: ["work-1"])
        XCTAssertEqual(plans.map(\.suffix), ["work-2", "work-3"])
    }

    func testTheBatchLimitsAreEnforced() {
        XCTAssertThrowsError(
            try BatchCloner.plans(
                appName: "Reader", bundleIdentifier: "com.example.reader",
                baseSuffix: "work", count: 0))
        XCTAssertThrowsError(
            try BatchCloner.plans(
                appName: "Reader", bundleIdentifier: "com.example.reader",
                baseSuffix: "work", count: BatchCloner.maximumClones + 1))
        XCTAssertThrowsError(
            try BatchCloner.plans(
                appName: "Reader", bundleIdentifier: "com.example.reader",
                baseSuffix: "  ", count: 1))
        XCTAssertThrowsError(
            try BatchCloner.plans(
                appName: "Reader", bundleIdentifier: "com.example.reader",
                baseSuffix: "work", count: 1,
                existingSuffixes: (1...BatchCloner.maximumClones).map { "work-\($0)" }))
    }

    func testSuffixesAreReadBackFromLibraryIdentifiers() {
        let suffixes = BatchCloner.existingSuffixes(
            bundleIdentifier: "com.example.reader",
            clones: [
                "com.example.reader", "com.example.reader.clone.work-1",
                "com.example.reader2", "other.app",
            ])
        XCTAssertEqual(suffixes, ["work-1"])
    }

    // MARK: - Kept builds

    func testOneCopyPerAppAndThePreviousOneIsRemoved() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rollback-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let store = UpdateRollbackStore(directoryURL: root.appendingPathComponent("store"))
        let first = try makePackage(in: root, named: "reader-1.ipa")
        let second = try makePackage(in: root, named: "reader-2.ipa")

        let keptFirst = try await store.createBackup(
            bundleIdentifier: "com.example.reader", appName: "Reader", version: "1.0",
            archiveURL: first)
        let keptSecond = try await store.createBackup(
            bundleIdentifier: "com.example.reader", appName: "Reader", version: "2.0",
            archiveURL: second)

        let records = await store.records()
        XCTAssertEqual(records.count, 1, "one kept build per app")
        XCTAssertEqual(records.first?.version, "2.0")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: keptFirst.backupArchiveURL.path),
            "the superseded copy is deleted, not left behind")
        XCTAssertTrue(FileManager.default.fileExists(atPath: keptSecond.backupArchiveURL.path))
        XCTAssertNotNil(keptSecond.archiveSHA256, "new rollback copies pin their exact bytes")
        let current = await store.backup(for: "com.example.reader")
        XCTAssertEqual(current?.id, keptSecond.id)
    }

    func testRollbackRestoreRejectsTamperedArchiveBytes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rollback-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = UpdateRollbackStore(directoryURL: root.appendingPathComponent("store"))
        let package = try makePackage(in: root, named: "reader.ipa")
        let backup = try await store.createBackup(
            bundleIdentifier: "com.example.reader", appName: "Reader",
            version: "1.0", archiveURL: package)

        try Data(repeating: 0x41, count: 4_096).write(to: backup.backupArchiveURL)
        do {
            _ = try await store.verifiedArchiveURL(for: backup.id)
            XCTFail("a modified rollback package must not be restored")
        } catch let error as UpdateRollbackStore.StoreError {
            XCTAssertEqual(error, .archiveHashMismatch)
        }
    }

    func testPruningForgetsAppsNoLongerInTheLibrary() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rollback-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = UpdateRollbackStore(directoryURL: root.appendingPathComponent("store"))
        let reader = try makePackage(in: root, named: "reader.ipa")
        let notes = try makePackage(in: root, named: "notes.ipa")
        _ = try await store.createBackup(
            bundleIdentifier: "com.example.reader", appName: "Reader", version: "1.0",
            archiveURL: reader)
        _ = try await store.createBackup(
            bundleIdentifier: "com.example.notes", appName: "Notes", version: "1.0",
            archiveURL: notes)

        try await store.prune(keeping: ["com.example.reader"])
        let records = await store.records()
        XCTAssertEqual(records.map(\.bundleIdentifier), ["com.example.reader"])
    }

    func testAMissingPackageIsRefused() async {
        let store = UpdateRollbackStore(
            directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("rollback-\(UUID().uuidString)", isDirectory: true))
        do {
            _ = try await store.createBackup(
                bundleIdentifier: "com.example.reader", appName: "Reader", version: "1.0",
                archiveURL: nil)
            XCTFail("a missing package must not be recorded as kept")
        } catch let error as UpdateRollbackStore.StoreError {
            XCTAssertEqual(error, .missingArchive)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    private func makePackage(in directory: URL, named name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(repeating: 0x50, count: 4_096).write(to: url)
        return url
    }
}

extension ServiceBusyCooldown {
    /// `canAttempt` spelled for readability in the tests above.
    fileprivate func canStartNow() async -> Bool { await canAttempt() }
}
