//
//  JobQueueStoreTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Queue transitions: legal moves, idempotent repeats, typed
/// failures for illegal ones.
final class JobQueueStoreTests: XCTestCase {
    private enum PersistenceFailure: Error { case unavailable }

    private struct FailingPersistence: JobQueuePersisting {
        let failLoad: Bool

        func loadStates() throws -> [String: JobState] {
            if failLoad { throw PersistenceFailure.unavailable }
            return [:]
        }

        func saveStates(_ states: [String: JobState]) throws {
            throw PersistenceFailure.unavailable
        }
    }

    func testPersistenceFailureDoesNotCommitAnInMemoryTransition() async throws {
        let store = try JobQueueStore(persistence: FailingPersistence(failLoad: false))
        do {
            _ = try await store.enqueue(id: "durable")
            XCTFail("a failed durable write must refuse the enqueue")
        } catch PersistenceFailure.unavailable {
            let state = await store.state(of: "durable")
            XCTAssertNil(state)
        }
    }

    func testRestoreRejectsUnsafePersistedIdentifiers() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "job-queue-\(UUID().uuidString)",
                isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        let ledger = directory.appendingPathComponent(".queue.json")
        try JSONEncoder().encode(["../escape": JobState.queued]).write(to: ledger)

        XCTAssertThrowsError(
            try JobQueueStore(
                persistence: FileJobQueuePersistence(directory: directory))
        ) { error in
            XCTAssertEqual(
                error as? JobQueueStore.QueueError,
                .invalidJobID("../escape"))
        }
    }

    func testStartupInterruptionRetiresActiveWorkWithoutRequeueing() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "job-recovery-\(UUID().uuidString)",
                isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = FileJobQueuePersistence(directory: directory)
        let first = try JobQueueStore(persistence: persistence)
        _ = try await first.enqueue(id: "active")
        try await first.transition("active", to: .preparing)
        try await first.transition("active", to: .running)
        _ = try await first.enqueue(id: "waiting")

        let restored = try JobQueueStore(persistence: persistence)
        let interrupted = try await restored.interruptActiveJobs()
        XCTAssertEqual(interrupted, ["active", "waiting"])
        let states = await restored.snapshot()
        XCTAssertEqual(states["active"], .interrupted)
        XCTAssertEqual(states["waiting"], .interrupted)
        XCTAssertEqual(
            JobRecoveryCoordinator().requeuePlan(from: [
                .init(jobID: "active", state: .interrupted, step: 2),
                .init(jobID: "waiting", state: .interrupted, step: 0),
            ]), [])
    }

    func testRestoreFailureIsNotReportedAsAnEmptyQueue() {
        XCTAssertThrowsError(
            try JobQueueStore(
                persistence: FailingPersistence(failLoad: true)))
    }
    func testEnqueueRejectsUnsafeIdentifiers() async throws {
        let store = JobQueueStore()
        for id in ["", "../escape", ".hidden", "a/b", "a\\b"] {
            do {
                _ = try await store.enqueue(id: id)
                XCTFail("unsafe identifier should be rejected: \(id)")
            } catch let error as JobQueueStore.QueueError {
                XCTAssertEqual(error, .invalidJobID(id))
            }
        }
    }

    func testEnqueueStartsQueuedAndRejectsDuplicates() async throws {
        let store = JobQueueStore()
        let first = try await store.enqueue(id: "a")
        XCTAssertEqual(first, .queued)
        do {
            _ = try await store.enqueue(id: "a")
            XCTFail("duplicate enqueue should throw")
        } catch let error as JobQueueStore.QueueError {
            XCTAssertEqual(error, .duplicateJob("a"))
        }
    }

    func testHappyPathWalksForward() async throws {
        let store = JobQueueStore()
        _ = try await store.enqueue(id: "j")
        try await store.transition("j", to: .preparing)
        try await store.transition("j", to: .running)
        try await store.transition("j", to: .verifying)
        try await store.transition("j", to: .completed)
        let state = await store.state(of: "j")
        XCTAssertEqual(state, .completed)
        let active = await store.activeCount
        XCTAssertEqual(active, 0)
    }

    func testFailedAndInterruptedJobsDoNotCountAsActiveWork() async throws {
        let store = JobQueueStore()
        _ = try await store.enqueue(id: "failed")
        try await store.transition("failed", to: .preparing)
        try await store.transition("failed", to: .failed)
        var active = await store.activeCount
        XCTAssertEqual(active, 0)

        try await store.transition("failed", to: .retryPending)
        active = await store.activeCount
        XCTAssertEqual(active, 1)
        try await store.transition("failed", to: .cancelled)
        active = await store.activeCount
        XCTAssertEqual(active, 0)
    }

    func testRepeatedTransitionIsIdempotent() async throws {
        let store = JobQueueStore()
        _ = try await store.enqueue(id: "j")
        try await store.transition("j", to: .preparing)
        try await store.transition("j", to: .preparing)
        let state = await store.state(of: "j")
        XCTAssertEqual(state, .preparing)
    }

    func testIllegalJumpThrows() async throws {
        let store = JobQueueStore()
        _ = try await store.enqueue(id: "j")
        do {
            try await store.transition("j", to: .completed)
            XCTFail("queued -> completed must be rejected")
        } catch let error as JobQueueStore.QueueError {
            XCTAssertEqual(
                error,
                .illegalTransition(from: .queued, to: .completed))
        }
    }
}
