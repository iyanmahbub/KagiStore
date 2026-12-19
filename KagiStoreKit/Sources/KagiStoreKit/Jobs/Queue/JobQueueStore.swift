import Foundation

/// In-memory job queue with validated, idempotent transitions.
///
/// Every move goes through `JobState.canTransition`, so an illegal
/// jump throws instead of corrupting the lifecycle; re-sending the
/// current state is a no-op, which keeps retrying callers safe.
public actor JobQueueStore {
    public enum QueueError: Error, Equatable {
        case duplicateJob(String)
        case unknownJob(String)
        case illegalTransition(from: JobState, to: JobState)
    }

    private var states: [String: JobState] = [:]

    public init() {}

    /// Adds a job in `queued` state.
    public func enqueue(id: String) throws -> JobState {
        guard states[id] == nil else {
            throw QueueError.duplicateJob(id)
        }
        states[id] = .queued
        return .queued
    }

    public func state(of id: String) -> JobState? {
        states[id]
    }

    /// Moves a job forward; repeating the current state succeeds
    /// without change.
    public func transition(_ id: String, to next: JobState) throws {
        guard let current = states[id] else {
            throw QueueError.unknownJob(id)
        }
        guard current != next else { return }
        guard current.canTransition(to: next) else {
            throw QueueError.illegalTransition(from: current, to: next)
        }
        states[id] = next
    }

    /// Jobs that still have somewhere to go.
    public var activeCount: Int {
        states.values.filter { !$0.isTerminal }.count
    }

    public func removeAll() {
        states.removeAll()
    }
}
