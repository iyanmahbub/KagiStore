//
//  MigrationRunner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Applies pending migrations from a `MigrationPlan` exactly once
/// each, recording what has run so a second pass is a no-op.
/// Where applied versions are recorded.
public protocol MigrationStorage: Sendable {
    func appliedVersions() throws -> Set<Int>
    func markApplied(version: Int) throws
}

public struct MigrationRunner: Sendable {
    /// Storage for tests and processes that do not persist yet.
    public final class InMemoryStorage: MigrationStorage,
        @unchecked Sendable
    {
        private let lock = NSLock()
        private var applied = Set<Int>()

        public init() {}

        public func appliedVersions() throws -> Set<Int> {
            lock.lock()
            defer { lock.unlock() }
            return applied
        }

        public func markApplied(version: Int) throws {
            lock.lock()
            applied.insert(version)
            lock.unlock()
        }
    }

    private let plan: MigrationPlan
    private let storage: MigrationStorage

    public init(plan: MigrationPlan, storage: MigrationStorage) {
        self.plan = plan
        self.storage = storage
    }

    /// Runs every not-yet-applied migration in order and returns the
    /// versions that were applied in this pass.
    @discardableResult
    public func runPending() throws -> [Int] {
        let done = try storage.appliedVersions()
        var ran: [Int] = []
        for migration in plan.migrations where !done.contains(migration.version) {
            try migration.migrate()
            try storage.markApplied(version: migration.version)
            ran.append(migration.version)
        }
        return ran
    }
}
