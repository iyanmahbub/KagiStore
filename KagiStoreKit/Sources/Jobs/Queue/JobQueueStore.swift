import Foundation

/// Where a queue's states live between launches.
///
/// The queue stays the owner of transition rules; persistence only
/// mirrors what it already accepted, so a store that fails to save
/// never fails a queue operation.
public protocol JobQueuePersisting: Sendable {
    /// Returns previously saved states, or an empty dictionary when
    /// nothing has been saved yet.
    func loadStates() throws -> [String: JobState]
    /// Mirrors the queue's current states.
    func saveStates(_ states: [String: JobState]) throws
}

/// JSON file persistence for `JobQueueStore`.
///
/// The file name starts with a dot: checkpoint files are named
/// `<jobID>.json` and `JobCheckpointStore` refuses dot-prefixed job
/// ids, so the ledger can never collide with a checkpoint in the
/// same directory.
public struct FileJobQueuePersistence: JobQueuePersisting {
    /// Where the ledger is written; a dot-prefixed file name in the
    /// shared jobs directory.
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent(".queue.json")
    }

    public func loadStates() throws -> [String: JobState] {
        guard let data = try? Data(contentsOf: fileURL) else {
            return [:]
        }
        return try JSONDecoder().decode([String: JobState].self, from: data)
    }

    public func saveStates(_ states: [String: JobState]) throws {
        let data = try JSONEncoder().encode(states)
        try AtomicFileWriter().write(data, to: fileURL)
    }
}

/// In-memory job queue with validated, idempotent transitions.
///
/// Every move goes through `JobState.canTransition`, so an illegal
/// jump throws instead of corrupting the lifecycle; re-sending the
/// current state is a no-op, which keeps retrying callers safe.
///
/// Callers that construct the store without persistence get the
/// plain in-memory behavior; passing a `JobQueuePersisting` restores
/// the last saved states and mirrors every accepted mutation back.
public actor JobQueueStore {
    public enum QueueError: Error, Equatable {
        case duplicateJob(String)
        case unknownJob(String)
        case illegalTransition(from: JobState, to: JobState)
    }

    private var states: [String: JobState] = [:]
    private let persistence: JobQueuePersisting?

    /// Plain in-memory queue — nothing is written anywhere.
    public init() {
        persistence = nil
    }

    /// Queue that mirrors its states through `persistence`. A failed
    /// restore starts empty rather than blocking the caller; failed
    /// saves are swallowed after the mutation already succeeded.
    public init(persistence: JobQueuePersisting?) {
        self.persistence = persistence
        if let persistence, let restored = try? persistence.loadStates() {
            states = restored
        }
    }

    /// Adds a job in `queued` state; a restored job in another state
    /// counts as the duplicate it is.
    public func enqueue(id: String) throws -> JobState {
        guard states[id] == nil else {
            throw QueueError.duplicateJob(id)
        }
        states[id] = .queued
        persist()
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
        persist()
    }

    /// Jobs that still have somewhere to go.
    public var activeCount: Int {
        states.values.filter { !$0.isTerminal }.count
    }

    public func removeAll() {
        states.removeAll()
        persist()
    }

    /// Best-effort mirror: the mutation already stuck, so a write
    /// failure must not surface as a queue error.
    private func persist() {
        guard let persistence else { return }
        try? persistence.saveStates(states)
    }
}
