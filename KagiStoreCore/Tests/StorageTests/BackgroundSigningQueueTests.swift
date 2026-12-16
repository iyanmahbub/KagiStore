// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import XCTest
@testable import Storage

private actor WarningCounter {
    private var count = 0
    func increment() { count += 1 }
    func value() -> Int { count }
}

@MainActor
final class BackgroundSigningQueueTests: XCTestCase {
    @MainActor
    private final class AttemptCounter {
        private(set) var count = 0
        func increment() -> Int { count += 1; return count }
    }

    @MainActor
    private final class QueueProbe {
        var active = 0
        var peak = 0
        var started: [Int] = []
        private var continuations: [Int: CheckedContinuation<Void, Never>] = [:]

        func perform(_ id: Int) async -> Int {
            active += 1
            peak = max(peak, active)
            started.append(id)
            await withCheckedContinuation { continuation in
                continuations[id] = continuation
            }
            active -= 1
            return id
        }

        func release(_ id: Int) {
            continuations.removeValue(forKey: id)?.resume()
        }
    }

    func testActorQueueRunsJobsInFIFOOrderWithoutOverlap() async {
        let queue = MainActorSerialGate()
        let probe = QueueProbe()
        let first = Task { await queue.run { await probe.perform(1) } }
        await waitUntil { probe.started == [1] }

        let second = Task { await queue.run { await probe.perform(2) } }
        await waitUntil { await queue.waitingJobCount == 1 }
        let third = Task { await queue.run { await probe.perform(3) } }
        await waitUntil { await queue.waitingJobCount == 2 }

        probe.release(1)
        await waitUntil { probe.started == [1, 2] }
        probe.release(2)
        await waitUntil { probe.started == [1, 2, 3] }
        probe.release(3)
        let firstResult = await first.value
        let secondResult = await second.value
        let thirdResult = await third.value
        XCTAssertEqual(firstResult, 1)
        XCTAssertEqual(secondResult, 2)
        XCTAssertEqual(thirdResult, 3)
        XCTAssertEqual(probe.peak, 1)
        XCTAssertEqual(probe.started, [1, 2, 3])
    }

    func testTransientFailuresRetryAtMostTwiceAndThenSucceed() async throws {
        let attempts = AttemptCounter()
        let result = try await BackgroundSigningRetryPolicy.perform(baseDelay: .zero) {
            if attempts.increment() < 3 { throw SigningJobFailure.networkTimeout }
            return "ok"
        }
        XCTAssertEqual(result, "ok")
        XCTAssertEqual(attempts.count, 3)
    }

    func testDeterministicAndCooldownFailuresAreNotRetried() async {
        for failure in [
            SigningJobFailure.deterministic("invalid profile password"),
            SigningJobFailure.cooldownGated(503),
            SigningJobFailure.httpStatus(503)
        ] {
            let attempts = AttemptCounter()
            do {
                _ = try await BackgroundSigningRetryPolicy.perform(baseDelay: .zero) {
                    _ = attempts.increment()
                    throw failure
                } as String
                XCTFail("Expected \(failure)")
            } catch {
                XCTAssertEqual(attempts.count, 1)
            }
        }
        XCTAssertFalse(BackgroundSigningRetryPolicy.shouldRetry(SigningJobFailure.deterministic("revoked certificate")))
        XCTAssertFalse(BackgroundSigningRetryPolicy.shouldRetry(SigningJobFailure.httpStatus(503)))
        XCTAssertTrue(BackgroundSigningRetryPolicy.shouldRetry(SigningJobFailure.httpStatus(502)))
    }

    func testSigningIdentityIsPreservedOnlyWhileStillUsable() {
        let oldID = UUID()
        let fallback = UUID()
        XCTAssertEqual(
            SigningIdentityPreference.preferred(previousIdentityID: oldID, validCandidateIDs: [fallback, oldID]),
            oldID
        )
        XCTAssertEqual(
            SigningIdentityPreference.preferred(previousIdentityID: oldID, validCandidateIDs: [fallback]),
            fallback
        )
        XCTAssertNil(SigningIdentityPreference.preferred(previousIdentityID: oldID, validCandidateIDs: []))
    }

    func testSecondaryPersistenceFailureDoesNotChangePrimarySuccess() async {
        let warnings = WarningCounter()
        await SecondarySigningEffect.perform({
            throw SigningJobFailure.deterministic("receipt store unavailable")
        }, onFailure: { _ in await warnings.increment() })
        let warningCount = await warnings.value()
        XCTAssertEqual(warningCount, 1)
    }

    private func waitUntil(
        file: StaticString = #filePath,
        line: UInt = #line,
        predicate: @escaping @MainActor () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if await predicate() { return }
            await Task.yield()
        }
        XCTFail("Timed out waiting for the queue state", file: file, line: line)
    }
}
