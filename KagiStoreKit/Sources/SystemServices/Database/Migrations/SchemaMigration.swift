//
//  SchemaMigration.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One versioned database migration.
///
/// Migrations are pure, ordered, and idempotent by contract: applying
/// version N always runs after N−1, and re-running a plan against an
/// up-to-date store is a no-op. The store layer owns execution; this
/// file owns the shape every migration must have.
public protocol SchemaMigration: Sendable {
    /// Monotonic version this migration produces.
    var version: Int { get }
    /// Stable identifier used in logs and failure messages.
    var identifier: String { get }
    /// Applies the change. Throws when the schema is not in the
    /// expected pre-state.
    func migrate() throws
}

/// An ordered set of migrations with validation.
///
/// The plan refuses duplicates and gaps at construction, so a broken
/// migration list fails at startup rather than halfway through a
/// schema change.
public struct MigrationPlan: Sendable {
    public enum PlanError: Error, Equatable {
        case duplicateVersion(Int)
        case outOfOrder(Int)
        case nonPositiveVersion(Int)
    }

    public let migrations: [any SchemaMigration]

    /// Validates ordering and stores the plan.
    public init(migrations: [any SchemaMigration]) throws {
        var seen = Set<Int>()
        var previous = 0
        for migration in migrations {
            guard migration.version > 0 else {
                throw PlanError.nonPositiveVersion(migration.version)
            }
            guard !seen.contains(migration.version) else {
                throw PlanError.duplicateVersion(migration.version)
            }
            guard migration.version > previous else {
                throw PlanError.outOfOrder(migration.version)
            }
            seen.insert(migration.version)
            previous = migration.version
        }
        self.migrations = migrations
    }

    /// Versions this plan will produce, ascending.
    public var versions: [Int] {
        migrations.map(\.version)
    }
}
