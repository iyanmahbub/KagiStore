//
//  JobQueueStore.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Where a queue's states live between launches.
///
/// The queue stays the owner of transition rules. When persistence is
/// configured, a transition is committed in memory only if its durable
/// mirror succeeds; failures are returned to the caller and rolled back.
public protocol JobQueuePersisting: Sendable {
    /// Returns previously saved states, or an empty dictionary when
    /// nothing has been saved yet.
    func loadStates() throws -> [String: JobState]
    /// Durably mirrors the queue's current states or throws without
    /// changing the caller's committed state.
    func saveStates(_ states: [String: JobState]) throws
}

/// JSON file persistence for `JobQueueStore`.
///
/// The file name starts with a dot: checkpoint enumeration ignores
/// hidden JSON files, so the queue ledger cannot be mistaken for a
/// per-job checkpoint in the shared jobs directory.
public struct FileJobQueuePersistence: JobQueuePersisting {
    public enum PersistenceError: Error, Equatable {
        case unsafeLedgerFile
        case unsafeLedgerDirectory
    }

    /// Where the ledger is written; a dot-prefixed file name in the
    /// shared jobs directory.
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent(".queue.json")
    }

    public func loadStates() throws -> [String: JobState] {
        try validateDirectory()
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return [:]
        }
        let values = try fileURL.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw PersistenceError.unsafeLedgerFile
        }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode([String: JobState].self, from: data)
    }

    public func saveStates(_ states: [String: JobState]) throws {
        try validateDirectory()
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let values = try fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw PersistenceError.unsafeLedgerFile
            }
        }
        let data = try JSONEncoder().encode(states)
        try AtomicFileWriter().write(data, to: fileURL)
    }

    private func validateDirectory() throws {
        let directory = fileURL.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        let values = try directory.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw PersistenceError.unsafeLedgerDirectory
        }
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
/// Restoration is throwing so unreadable or corrupt state cannot look
/// like an empty queue.
public actor JobQueueStore {
    public enum QueueError: Error, Equatable {
        case duplicateJob(String)
        case invalidJobID(String)
        case unknownJob(String)
        case illegalTransition(from: JobState, to: JobState)
    }

    private var states: [String: JobState] = [:]
    private let persistence: JobQueuePersisting?

    /// Plain in-memory queue — nothing is written anywhere.
    public init() {
        persistence = nil
    }

    /// Queue that mirrors its states through `persistence`. An unreadable
    /// durable ledger prevents construction; failed saves roll back the
    /// in-memory mutation and are returned to the caller.
    public init(persistence: JobQueuePersisting?) throws {
        self.persistence = persistence
        if let persistence {
            let restored = try persistence.loadStates()
            for id in restored.keys where !Self.isValidJobID(id) {
                throw QueueError.invalidJobID(id)
            }
            states = restored
        }
    }

    /// Adds a job in `queued` state; a restored job in another state
    /// counts as the duplicate it is.
    public func enqueue(id: String) throws -> JobState {
        guard Self.isValidJobID(id) else { throw QueueError.invalidJobID(id) }
        guard states[id] == nil else {
            throw QueueError.duplicateJob(id)
        }
        states[id] = .queued
        do {
            try persist()
        } catch {
            states[id] = nil
            throw error
        }
        return .queued
    }

    public func state(of id: String) -> JobState? {
        states[id]
    }

    /// Stable snapshot used by the owning queue to recover after a process
    /// restart. The caller must not infer that an interrupted operation is
    /// safe to replay from this state alone.
    public func snapshot() -> [String: JobState] {
        states
    }

    /// Retires all persisted in-flight work at startup. Requests themselves
    /// are intentionally not reconstructed, so uncertain work is never
    /// replayed without an explicit safe checkpoint and original inputs.
    @discardableResult
    public func interruptActiveJobs() throws -> [String] {
        let interrupted = states.compactMap { id, state in
            state.isActive ? id : nil
        }.sorted()
        guard !interrupted.isEmpty else { return [] }
        let previous = states
        for id in interrupted {
            states[id] = .interrupted
        }
        do {
            try persist()
        } catch {
            states = previous
            throw error
        }
        return interrupted
    }

    /// Completes an interrupted job only after an explicit external
    /// confirmation has verified its side effect. This is intentionally not
    /// part of the generic transition graph.
    public func confirmInterruptedCompletion(id: String) throws {
        guard let current = states[id] else {
            throw QueueError.unknownJob(id)
        }
        guard current == .interrupted else {
            throw QueueError.illegalTransition(from: current, to: .completed)
        }
        states[id] = .completed
        do {
            try persist()
        } catch {
            states[id] = current
            throw error
        }
    }

    /// Removes one retained job from the durable ledger transactionally.
    public func remove(id: String) throws {
        guard let previous = states.removeValue(forKey: id) else { return }
        do {
            try persist()
        } catch {
            states[id] = previous
            throw error
        }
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
        do {
            try persist()
        } catch {
            states[id] = current
            throw error
        }
    }

    /// Jobs that still have somewhere to go.
    public var activeCount: Int {
        states.values.filter(\.isActive).count
    }

    public func removeAll() throws {
        let previous = states
        states.removeAll()
        do {
            try persist()
        } catch {
            states = previous
            throw error
        }
    }

    private static func isValidJobID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128
            && id != "." && id != ".."
            && !id.hasPrefix(".")
            && !id.contains("/") && !id.contains("\\")
            && !id.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
    }

    private func persist() throws {
        try persistence?.saveStates(states)
    }
}
