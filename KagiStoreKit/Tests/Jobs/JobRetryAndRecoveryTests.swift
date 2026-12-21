import XCTest
@testable import KagiStoreKit

/// Backoff math and the recovery requeue plan.
final class JobRetryAndRecoveryTests: XCTestCase {
    // MARK: - RetryPolicy

    func testBackoffGrowsAndCaps() {
        let policy = RetryPolicy(maxAttempts: 6,
                                 baseDelay: 2, maxDelay: 10)
        XCTAssertEqual(policy.delay(beforeAttempt: 1), 2)
        XCTAssertEqual(policy.delay(beforeAttempt: 2), 4)
        XCTAssertEqual(policy.delay(beforeAttempt: 3), 8)
        XCTAssertEqual(policy.delay(beforeAttempt: 4), 10,
                       "doubling stops at the cap")
        XCTAssertNil(policy.delay(beforeAttempt: 6),
                     "attempt 6 is the last; no delay after it")
    }

    func testSingleAttemptPolicyNeverRetries() {
        let policy = RetryPolicy(maxAttempts: 1)
        XCTAssertFalse(policy.shouldRetry(attempt: 1))
        XCTAssertNil(policy.delay(beforeAttempt: 1))
    }

    // MARK: - Recovery plan

    func testPlanRequeuesOnlyRecoverableStates() {
        let checkpoints = [
            JobCheckpointStore.Checkpoint(jobID: "crashed",
                                          state: .interrupted, step: 2,
                                          safeResumeStep: 2),
            JobCheckpointStore.Checkpoint(jobID: "waiting",
                                          state: .retryPending, step: 5,
                                          safeResumeStep: 5),
            JobCheckpointStore.Checkpoint(jobID: "done",
                                          state: .completed, step: 9),
            JobCheckpointStore.Checkpoint(jobID: "unmarked-interruption",
                                          state: .interrupted, step: 3),
            JobCheckpointStore.Checkpoint(jobID: "stopped",
                                          state: .cancelled, step: 1,
                                          safeResumeStep: 1),
            JobCheckpointStore.Checkpoint(jobID: "busted",
                                          state: .failed, step: 4),
        ]
        let plan = JobRecoveryCoordinator().requeuePlan(from: checkpoints)
        XCTAssertEqual(plan, ["crashed", "waiting"],
                       "sorted; failed/completed/cancelled excluded")
    }

    func testEmptyCheckpointsGiveEmptyPlan() {
        XCTAssertTrue(
            JobRecoveryCoordinator().requeuePlan(from: []).isEmpty)
    }
}
