import Foundation

/// Recovers persisted job metadata without reconstructing or replaying work.
/// Requests, credentials, and external side effects are deliberately not part
/// of the journal, so every in-flight job is retired as interrupted and shown
/// to the user for review.
public struct JobRecoveryCoordinator: Sendable {
    public struct RecoveredJob: Sendable, Equatable {
        public let id: String
        public let state: JobState
        public let title: String
        public let step: Int
        public let updatedAt: Date?

        public init(id: String, state: JobState, title: String,
                    step: Int, updatedAt: Date?) {
            self.id = id
            self.state = state
            self.title = title
            self.step = step
            self.updatedAt = updatedAt
        }
    }

    public init() {}

    /// Interruption is committed before records are returned. If either the
    /// state ledger or checkpoints are corrupt/unwritable, recovery throws and
    /// the owning queue must refuse new work rather than claim recovery worked.
    public func recover(jobStore: JobQueueStore,
                        checkpointStore: JobCheckpointStore?) async throws -> [RecoveredJob] {
        let initialStates = await jobStore.snapshot()
        let checkpointList: [JobCheckpointStore.Checkpoint]
        if let checkpointStore {
            checkpointList = try await checkpointStore.all()
        } else {
            checkpointList = []
        }
        let checkpoints = Dictionary(uniqueKeysWithValues:
            checkpointList.map { ($0.jobID, $0) })

        let interruptedIDs = try await jobStore.interruptActiveJobs()
        if let checkpointStore {
            for id in interruptedIDs {
                let previous = checkpoints[id]
                try await checkpointStore.save(.init(
                    jobID: id,
                    state: .interrupted,
                    step: previous?.step ?? 0,
                    safeResumeStep: nil,
                    title: previous?.title))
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
                title: checkpoint?.title ?? "Recovered install \(id.prefix(8))",
                step: checkpoint?.step ?? 0,
                updatedAt: checkpoint?.updatedAt)
        }
    }
}
