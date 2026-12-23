//
//  InstallQueueCancellationTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

/// Generation-token cancellation for installs: a cancel signals the
/// worker, retires its generation, and the row lands on `.cancelled`
/// — never on a stale success or failure the worker produced while
/// it was being stopped. Cleanup runs exactly once so one lease
/// governs the queue.
final class InstallQueueCancellationTests: XCTestCase {
    /// Holds a material resolution open so a cancel can land mid-run.
    private final class Hold: @unchecked Sendable {
        private let lock = NSLock()
        private var released = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                lock.lock()
                if released {
                    lock.unlock()
                    cont.resume()
                    return
                }
                waiters.append(cont)
                lock.unlock()
            }
        }

        func release() {
            lock.lock()
            released = true
            let pending = waiters
            waiters.removeAll()
            lock.unlock()
            for waiter in pending { waiter.resume() }
        }
    }

    /// Counts material resolutions across jobs, lock-protected so the
    /// sendable closure can touch it.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }
    }

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeRequest() -> InstallRequest {
        InstallRequest(
            source: .local(directory.appendingPathComponent("missing.ipa")),
            channel: .export,
            workspaceDirectory: directory)
    }

    private func state(of queue: InstallQueue, id: UUID) async -> InstallQueue.JobState? {
        let jobs = await queue.snapshot()
        return jobs.first(where: { $0.id == id })?.state
    }

    private func wait(
        for queue: InstallQueue, id: UUID,
        timeout: TimeInterval = 5,
        until predicate: @escaping (InstallQueue.JobState) -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let state = await state(of: queue, id: id), predicate(state) {
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("job state never matched within \(timeout)s")
    }

    func testActiveIdempotencyKeyReturnsExistingJobInsteadOfQueuingDuplicate() async throws {
        let hold = Hold()
        let queue = InstallQueue(
            pipeline: InstallPipeline(material: { _ in
                await hold.wait()
                throw InstallFailure.identityUnavailable("released")
            }))
        let key = "library-preparation:test-package:export"
        let first = await queue.submit(
            makeRequest(), title: "Reviewed package", idempotencyKey: key)
        try await wait(for: queue, id: first) {
            if case .running = $0 { return true }
            return false
        }
        let duplicate = await queue.submit(
            makeRequest(), title: "Reviewed package", idempotencyKey: key)
        XCTAssertEqual(duplicate, first)
        let snapshot = await queue.snapshot()
        XCTAssertEqual(snapshot.filter { $0.idempotencyKey == key }.count, 1)
        hold.release()
        try await wait(for: queue, id: first) {
            if case .failed = $0 { return true }
            return false
        }
    }

    func testCancelSignalsTheWorkerAndFinishesCancelledNotFailed() async throws {
        let queue = InstallQueue(
            pipeline: InstallPipeline(material: { _ in
                // Cooperative: cancellation surfaces as CancellationError.
                try await Task.sleep(nanoseconds: 60_000_000_000)
                throw InstallFailure.identityUnavailable("unreachable")
            }))
        let id = await queue.submit(makeRequest(), title: "Signal")
        try await wait(for: queue, id: id) {
            if case .running = $0 { return true }
            return false
        }
        await queue.cancel(id)
        try await wait(for: queue, id: id) {
            if case .cancelled = $0 { return true }
            return false
        }
        guard case .cancelled? = await state(of: queue, id: id) else {
            return XCTFail("a signalled cancel must land on .cancelled, " + "never on a failure the stop itself produced")
        }
    }

    func testCancelWinsOverAFailureTheWorkerProducesAfterRetirement() async throws {
        let hold = Hold()
        let queue = InstallQueue(
            pipeline: InstallPipeline(material: { _ in
                await hold.wait()
                throw InstallFailure.identityUnavailable("released")
            }))
        let id = await queue.submit(makeRequest(), title: "Retired")
        try await wait(for: queue, id: id) {
            if case .running = $0 { return true }
            return false
        }
        await queue.cancel(id)
        // The row keeps its running state until the worker unwinds —
        // the slot is not handed to anyone else meanwhile.
        guard case .running? = await state(of: queue, id: id) else {
            return XCTFail("the row stays running while the worker stops")
        }
        hold.release()
        try await wait(for: queue, id: id) {
            if case .cancelled = $0 { return true }
            if case .failed = $0 { return true }
            return false
        }
        guard case .cancelled? = await state(of: queue, id: id) else {
            return XCTFail("a retired run must report the cancellation, " + "not the failure it produced while stopping")
        }
    }

    func testOneLeaseWhileTheRetiredWorkerIsStillStopping() async throws {
        let hold = Hold()
        let calls = Counter()
        let queue = InstallQueue(
            pipeline: InstallPipeline(material: { _ in
                if calls.next() == 1 {
                    await hold.wait()
                    throw InstallFailure.identityUnavailable("released")
                }
                throw InstallFailure.identityUnavailable("second job")
            }))
        let first = await queue.submit(makeRequest(), title: "First")
        try await wait(for: queue, id: first) {
            if case .running = $0 { return true }
            return false
        }
        await queue.cancel(first)
        let second = await queue.submit(makeRequest(), title: "Second")
        // One lease: the second job waits while the first still owns
        // the slot, even though the first is retiring.
        try await Task.sleep(nanoseconds: 150_000_000)
        guard case .waiting? = await state(of: queue, id: second) else {
            return XCTFail("the second job must wait for the slot")
        }
        guard case .running? = await state(of: queue, id: first) else {
            return XCTFail("the retiring worker still holds the slot")
        }
        hold.release()
        try await wait(for: queue, id: first) {
            if case .cancelled = $0 { return true }
            return false
        }
        // The slot frees only after cleanup; the second job then runs
        // and fails on its own merits — not as collateral.
        try await wait(for: queue, id: second) {
            if case .failed = $0 { return true }
            if case .cancelled = $0 { return true }
            return false
        }
        guard case .failed? = await state(of: queue, id: second) else {
            return XCTFail("the second job is a fresh run: its own failure, " + "not the first job's cancellation")
        }
    }

    func testCancelOfAWaitingJobIsImmediate() async throws {
        let hold = Hold()
        let queue = InstallQueue(
            pipeline: InstallPipeline(material: { _ in
                await hold.wait()
                throw InstallFailure.identityUnavailable("released")
            }))
        let first = await queue.submit(makeRequest(), title: "Holder")
        try await wait(for: queue, id: first) {
            if case .running = $0 { return true }
            return false
        }
        let second = await queue.submit(makeRequest(), title: "Waiter")
        await queue.cancel(second)
        guard case .cancelled? = await state(of: queue, id: second) else {
            return XCTFail("a waiting job cancels immediately")
        }
        hold.release()
        try await wait(for: queue, id: first) {
            if case .failed = $0 { return true }
            if case .cancelled = $0 { return true }
            return false
        }
        // The cancelled waiter never starts: it stays cancelled.
        try await Task.sleep(nanoseconds: 150_000_000)
        guard case .cancelled? = await state(of: queue, id: second) else {
            return XCTFail("a cancelled waiter must never start")
        }
    }
}
