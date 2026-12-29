//
//  JobRecoveryCoordinator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Decides which checkpointed jobs may be requeued after a crash or
/// interruption. Only checkpoints with an explicit safe continuation
/// offset are eligible; ordinary interrupted work is never replayed by
/// inference. The plan is pure and never claims that arbitrary work resumed.
public struct JobRecoveryCoordinator: Sendable {
    public struct RecoveredJob: Sendable, Equatable {
        public let id: String
        public let state: JobState
        public let title: String
        public let step: Int
        public let updatedAt: Date?
        /// What the installation operation had reached when the app went away.
        /// Absent for jobs that are not installations.
        public let operation: JobCheckpointStore.Checkpoint.OperationSnapshot?

        public init(
            id: String, state: JobState, title: String,
            step: Int, updatedAt: Date?,
            operation: JobCheckpointStore.Checkpoint.OperationSnapshot? = nil
        ) {
            self.id = id
            self.state = state
            self.title = title
            self.step = step
            self.updatedAt = updatedAt
            self.operation = operation
        }

        /// Whether replaying this operation could repeat a signing, a handoff or
        /// an installation that may already have happened.
        public var requiresPrerequisiteCheck: Bool {
            operation?.needsPrerequisiteCheck ?? (step >= 3)
        }

        /// What the app may say about the interrupted operation.
        ///
        /// It is never "resumed": the journal does not hold the request, the
        /// credentials or the artifact, so nothing runs again by itself.
        public var outcomeDescription: String {
            switch state {
            case .completed:
                return "Completed in a previous session. Nothing was replayed."
            case .cancelled:
                return "Cancelled in a previous session."
            case .interrupted:
                if requiresPrerequisiteCheck {
                    return "Interrupted during signing or delivery. It was not replayed; "
                        + "check the device and the workspace before submitting it again."
                }
                return "Interrupted before signing. It was not replayed."
            case .failed:
                return "Failed in a previous session. It was not retried automatically."
            default:
                return "Recovered from a previous session. Nothing was replayed."
            }
        }
    }

    /// States a job may be requeued from. `completed` and
    /// `cancelled` are terminal; `failed` waits for an explicit
    /// retry policy instead of silent requeueing.
    public static let recoverableStates: Set<JobState> = [
        .interrupted, .retryPending,
    ]

    public init() {}

    /// Recovers persisted journal metadata without reconstructing or replaying
    /// work. Requests, credentials, and external side effects are deliberately
    /// absent from the journal, so all active entries are retired as interrupted
    /// and returned for user review.
    public func recover(
        jobStore: JobQueueStore,
        checkpointStore: JobCheckpointStore?
    ) async throws -> [RecoveredJob] {
        let initialStates = await jobStore.snapshot()
        let checkpointList: [JobCheckpointStore.Checkpoint]
        if let checkpointStore {
            checkpointList = try await checkpointStore.all()
        } else {
            checkpointList = []
        }
        let checkpoints = Dictionary(
            uniqueKeysWithValues:
                checkpointList.map { ($0.jobID, $0) })

        let interruptedIDs = try await jobStore.interruptActiveJobs()
        if let checkpointStore {
            for id in interruptedIDs {
                let previous = checkpoints[id]
                try await checkpointStore.save(
                    .init(
                        jobID: id,
                        state: .interrupted,
                        step: previous?.step ?? 0,
                        safeResumeStep: nil,
                        title: previous?.title,
                        operation: previous?.operation))
            }
        }

        let states = await jobStore.snapshot()
        return states.keys.sorted().compactMap { id in
            guard let state = states[id] else { return nil }
            let checkpoint = checkpoints[id]
            let wasActive = initialStates[id]?.isActive == true
            return RecoveredJob(
                id: id,
                state: wasActive ? .interrupted : state,
                title: checkpoint?.title ?? "Recovered install \\(id.prefix(8))",
                step: checkpoint?.step ?? 0,
                updatedAt: checkpoint?.updatedAt,
                operation: checkpoint?.operation)
        }
    }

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
