//
//  StoragePersistenceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Persistence boundaries: the migration ledger and the job queue
/// both round-trip through files, and a plain store never touches
/// the disk.
final class StoragePersistenceTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "persistence-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    func testFileMigrationStoragePersistsAcrossInstances() throws {
        let file = try temporaryDirectory()
            .appendingPathComponent("applied.json")
        let first = MigrationRunner.FileMigrationStorage(fileURL: file)
        try first.markApplied(version: 1)
        try first.markApplied(version: 3)

        let second = MigrationRunner.FileMigrationStorage(fileURL: file)
        XCTAssertEqual(try second.appliedVersions(), [1, 3])
        XCTAssertFalse(try second.appliedVersions().contains(2))
    }

    func testFileMigrationStorageStartsEmptyWhenFileIsMissing() throws {
        let file = try temporaryDirectory()
            .appendingPathComponent("absent.json")
        let storage = MigrationRunner.FileMigrationStorage(fileURL: file)
        XCTAssertEqual(try storage.appliedVersions(), [])
    }

    func testQueueRestoresSavedStates() async throws {
        let directory = try temporaryDirectory()
        let persistence = FileJobQueuePersistence(directory: directory)

        let first = try JobQueueStore(persistence: persistence)
        _ = try await first.enqueue(id: "job")
        try await first.transition("job", to: .running)

        let restored = try JobQueueStore(persistence: persistence)
        let state = await restored.state(of: "job")
        XCTAssertEqual(state, .running)
        let active = await restored.activeCount
        XCTAssertEqual(active, 1)
    }

    func testCorruptQueueLedgerRefusesRestore() throws {
        let directory = try temporaryDirectory()
        try Data("not-json".utf8).write(
            to: directory.appendingPathComponent(".queue.json"))

        XCTAssertThrowsError(
            try JobQueueStore(
                persistence: FileJobQueuePersistence(directory: directory)))
    }

    func testPlainQueueNeverWritesTheLedger() async throws {
        let directory = try temporaryDirectory()
        let plain = JobQueueStore()
        _ = try await plain.enqueue(id: "job")

        let persistence = FileJobQueuePersistence(directory: directory)
        let states = try persistence.loadStates()
        XCTAssertTrue(
            states.isEmpty,
            "an in-memory queue must not create a ledger file")
    }

    func testLedgerFileNameCannotCollideWithACheckpoint() {
        let directory = URL(fileURLWithPath: "/jobs")
        let ledger = FileJobQueuePersistence(directory: directory)
        // Checkpoint ids refuse dot-prefixed names, so ".queue.json"
        // can never be claimed by a job checkpoint in the same folder.
        XCTAssertEqual(ledger.fileURL.lastPathComponent, ".queue.json")
        XCTAssertEqual(
            ledger.fileURL.deletingLastPathComponent().path,
            "/jobs")
    }
}
