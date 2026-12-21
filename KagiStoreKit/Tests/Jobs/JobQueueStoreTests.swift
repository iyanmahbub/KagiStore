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

    func testRestoreFailureIsNotReportedAsAnEmptyQueue() {
        XCTAssertThrowsError(try JobQueueStore(
            persistence: FailingPersistence(failLoad: true)))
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
