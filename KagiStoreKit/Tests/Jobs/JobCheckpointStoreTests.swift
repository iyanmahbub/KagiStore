//
//  JobCheckpointStoreTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Checkpoint round trips and file-name safety.
final class JobCheckpointStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "ckpt-\(UUID().uuidString)",
                isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testSaveLoadRoundTrip() async throws {
        let store = JobCheckpointStore(directory: directory)
        let checkpoint = JobCheckpointStore.Checkpoint(
            jobID: "job-1", state: .running, step: 3)
        try await store.save(checkpoint)
        let loaded = try await store.load(jobID: "job-1")
        XCTAssertEqual(loaded?.jobID, "job-1")
        XCTAssertEqual(loaded?.state, .running)
        XCTAssertEqual(loaded?.step, 3)
    }

    func testCheckpointStoreRejectsSymlinkDirectory() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "checkpoint-link-\(UUID().uuidString)",
                isDirectory: true)
        let target = root.appendingPathComponent("target", isDirectory: true)
        let link = root.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(
            at: target,
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let store = JobCheckpointStore(directory: link)
        do {
            try await store.save(.init(jobID: "safe", state: .queued, step: 0))
            XCTFail("a checkpoint must not write through a symlinked directory")
        } catch let error as JobCheckpointStore.CheckpointError {
            XCTAssertEqual(error, .unsafeDirectory)
        }
    }

    func testCheckpointRejectsInvalidSafeResumeOffset() async throws {
        let store = JobCheckpointStore(directory: directory)
        let invalid = JobCheckpointStore.Checkpoint(
            jobID: "job-safe", state: .interrupted, step: 2,
            safeResumeStep: 3)
        do {
            try await store.save(invalid)
            XCTFail("resume offset cannot be beyond the recorded step")
        } catch let error as JobCheckpointStore.CheckpointError {
            XCTAssertEqual(error, .invalidStep("job-safe"))
        }
    }

    func testMissingCheckpointIsNil() async throws {
        let store = JobCheckpointStore(directory: directory)
        let loaded = try await store.load(jobID: "absent")
        XCTAssertNil(loaded)
    }

    func testUnsafeJobIdentifiersAreRefused() async throws {
        let store = JobCheckpointStore(directory: directory)
        for bad in ["../escape", "a/b", "..", "", ".hidden"] {
            do {
                try await store.save(
                    JobCheckpointStore.Checkpoint(
                        jobID: bad, state: .queued, step: 0))
                XCTFail("\(bad) should be refused")
            } catch let error as JobCheckpointStore.CheckpointError {
                XCTAssertEqual(error, .unsafeJobID(bad))
            }
        }
    }

    func testCorruptCheckpointIsReportedInsteadOfTreatedAsMissing() async throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("broken.json")
        try Data("not-json".utf8).write(to: file)
        let store = JobCheckpointStore(directory: directory)

        do {
            _ = try await store.load(jobID: "broken")
            XCTFail("corrupt checkpoint data must be surfaced")
        } catch {
            XCTAssertFalse(error is JobCheckpointStore.CheckpointError)
        }
        do {
            _ = try await store.all()
            XCTFail("enumerating checkpoints must report corrupt records")
        } catch {
            XCTAssertFalse(error is JobCheckpointStore.CheckpointError)
        }
    }

    func testLoadRejectsSymbolicLinkCheckpoint() async throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        let target = directory.appendingPathComponent("outside.json")
        try JSONEncoder().encode(
            JobCheckpointStore.Checkpoint(
                jobID: "link", state: .running, step: 1)
        ).write(to: target)
        let link = directory.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let store = JobCheckpointStore(directory: directory)

        do {
            _ = try await store.load(jobID: "link")
            XCTFail("symbolic-link checkpoints must be refused")
        } catch let error as JobCheckpointStore.CheckpointError {
            XCTAssertEqual(error, .unsafeCheckpointFile("link.json"))
        }
    }

    func testAllRejectsCheckpointWhoseEmbeddedIDEscapesFileNameRules() async throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("ordinary.json")
        let checkpoint = JobCheckpointStore.Checkpoint(
            jobID: "../outside", state: .running, step: 1)
        try JSONEncoder().encode(checkpoint).write(to: file)
        let store = JobCheckpointStore(directory: directory)

        do {
            _ = try await store.all()
            XCTFail("unsafe identifiers in persisted data must be rejected")
        } catch let error as JobCheckpointStore.CheckpointError {
            XCTAssertEqual(error, .unsafeJobID("../outside"))
        }
    }

    func testAllIgnoresHiddenQueueLedgerJSON() async throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appendingPathComponent(".queue.json"))
        let store = JobCheckpointStore(directory: directory)

        let checkpoints = try await store.all()
        XCTAssertEqual(checkpoints, [])
    }

    func testAllReturnsSortedCheckpoints() async throws {
        let store = JobCheckpointStore(directory: directory)
        for id in ["b", "a"] {
            try await store.save(
                JobCheckpointStore.Checkpoint(
                    jobID: id, state: .queued, step: 0))
        }
        let all = try await store.all()
        XCTAssertEqual(all.map(\.jobID), ["a", "b"])
        try await store.remove(jobID: "a")
        let after = try await store.all()
        XCTAssertEqual(after.map(\.jobID), ["b"])
    }
}
