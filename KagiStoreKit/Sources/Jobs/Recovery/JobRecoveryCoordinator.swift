import Foundation

/// Decides which checkpointed jobs may be requeued after a crash or
/// interruption. Only checkpoints with an explicit safe continuation
/// offset are eligible; ordinary interrupted work is never replayed by
/// inference. The plan is pure and never claims that arbitrary work resumed.
public struct JobRecoveryCoordinator: Sendable {
    /// States a job may be requeued from. `completed` and
    /// `cancelled` are terminal; `failed` waits for an explicit
    /// retry policy instead of silent requeueing.
    public static let recoverableStates: Set<JobState> = [
        .interrupted, .retryPending,
    ]

    public init() {}

    /// Job identifiers safe to push back to `queued`, sorted for
    /// deterministic recovery order.
    public func requeuePlan(
        from checkpoints: [JobCheckpointStore.Checkpoint]
    ) -> [String] {
        checkpoints
            .filter { Self.recoverableStates.contains($0.state) }
            .filter { checkpoint in
                guard let step = checkpoint.safeResumeStep else { return false }
                return checkpoint.step >= 0 && step >= 0 && step <= checkpoint.step
            }
            .filter { $0.state.canTransition(to: .queued) }
            .map(\.jobID)
            .sorted()
    }
}
