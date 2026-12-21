//
//  MigrationRunnerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Runner applies each migration once, in plan order.
final class MigrationRunnerTests: XCTestCase {
    private struct Recording: SchemaMigration {
        let version: Int
        let log: Recorder
        var identifier: String { "rec-\(version)" }
        func migrate() throws { log.values.append(version) }
    }

    private final class Recorder: @unchecked Sendable {
        var values: [Int] = []
    }

    func testRunsPendingMigrationsOnce() throws {
        let log = Recorder()
        let plan = try MigrationPlan(migrations: [
            Recording(version: 1, log: log),
            Recording(version: 2, log: log),
        ])
        let storage = MigrationRunner.InMemoryStorage()
        let runner = MigrationRunner(plan: plan, storage: storage)

        XCTAssertEqual(try runner.runPending(), [1, 2])
        XCTAssertEqual(log.values, [1, 2])
        XCTAssertEqual(
            try runner.runPending(), [],
            "second pass is a no-op")
        XCTAssertEqual(log.values, [1, 2])
    }

    func testSkipsAlreadyAppliedVersions() throws {
        let log = Recorder()
        let storage = MigrationRunner.InMemoryStorage()
        try storage.markApplied(version: 1)
        let plan = try MigrationPlan(migrations: [
            Recording(version: 1, log: log),
            Recording(version: 2, log: log),
        ])
        let runner = MigrationRunner(plan: plan, storage: storage)
        XCTAssertEqual(try runner.runPending(), [2])
        XCTAssertEqual(log.values, [2])
    }
}
