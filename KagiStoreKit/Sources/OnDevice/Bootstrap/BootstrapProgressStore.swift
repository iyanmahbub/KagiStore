//
//  BootstrapProgressStore.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A durable checkpoint for the on-device bootstrap lifecycle.
///
/// The state enum describes legal moves; this store makes those moves survive
/// process termination. It deliberately does not claim that a step's work ran:
/// the bootstrap runner must complete a step before calling advance(to:).
public final class BootstrapProgressStore {
    private struct Checkpoint: Codable, Equatable {
        let schema: Int
        let state: BootstrapState
        let updatedAt: Date

        static let currentSchema = 1
    }

    public enum StoreError: Error, Equatable {
        case corruptCheckpoint
        case unsupportedSchema(Int)
        case noActiveCheckpoint
        case illegalTransition(from: BootstrapState, to: BootstrapState)
        case removalNotValidated
        case invalidInitialState(BootstrapState)
    }

    private let defaults: UserDefaults
    private let key: String
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let lock = NSLock()

    public init(
        defaults: UserDefaults = .standard,
        key: String = "kagistore.bootstrap.checkpoint"
    ) {
        self.defaults = defaults
        self.key = key
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
    }

    /// Returns the last durable state, or nil before bootstrap has started.
    /// Corrupt or future-version data is surfaced instead of silently reset.
    public func currentState() throws -> BootstrapState? {
        lock.lock()
        defer { lock.unlock() }
        return try readCheckpoint()?.state
    }

    /// Creates the initial checkpoint exactly once. Repeated calls resume it.
    @discardableResult
    public func startIfNeeded(initialState: BootstrapState = .install) throws -> BootstrapState {
        lock.lock()
        defer { lock.unlock() }

        if let checkpoint = try readCheckpoint() {
            return checkpoint.state
        }

        guard initialState == .install || initialState == .initialize else {
            throw StoreError.invalidInitialState(initialState)
        }
        try writeCheckpoint(state: initialState)
        return initialState
    }

    /// Persists a lifecycle transition after the caller has completed that step.
    @discardableResult
    public func advance(to next: BootstrapState) throws -> BootstrapState {
        lock.lock()
        defer { lock.unlock() }

        guard let current = try readCheckpoint()?.state else {
            throw StoreError.noActiveCheckpoint
        }
        guard current.canTransition(to: next) else {
            throw StoreError.illegalTransition(from: current, to: next)
        }

        try writeCheckpoint(state: next)
        return next
    }

    /// Clears the checkpoint only after the removal lifecycle reached remove.
    public func clearAfterRemoval() throws {
        lock.lock()
        defer { lock.unlock() }

        guard let current = try readCheckpoint()?.state else {
            throw StoreError.noActiveCheckpoint
        }
        guard current == .remove else {
            throw StoreError.removalNotValidated
        }
        defaults.removeObject(forKey: key)
    }

    private func readCheckpoint() throws -> Checkpoint? {
        guard let data = defaults.data(forKey: key) else { return nil }
        let checkpoint: Checkpoint
        do {
            checkpoint = try decoder.decode(Checkpoint.self, from: data)
        } catch {
            throw StoreError.corruptCheckpoint
        }
        guard checkpoint.schema == Checkpoint.currentSchema else {
            throw StoreError.unsupportedSchema(checkpoint.schema)
        }
        return checkpoint
    }

    private func writeCheckpoint(state: BootstrapState) throws {
        let checkpoint = Checkpoint(
            schema: Checkpoint.currentSchema,
            state: state,
            updatedAt: Date()
        )
        do {
            defaults.set(try encoder.encode(checkpoint), forKey: key)
        } catch {
            throw StoreError.corruptCheckpoint
        }
    }
}
