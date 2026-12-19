import Foundation

/// Decides which checkpointed jobs may be requeued after a crash or
/// interruption. The plan is pure: recovery code applies it through
/// `JobQueueStore`, which validates each transition again.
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
            .filter { $0.state.canTransition(to: .queued) }
            .map(\.jobID)
            .sorted()
    }
}
