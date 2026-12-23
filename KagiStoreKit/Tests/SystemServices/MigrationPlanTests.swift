//
//  MigrationPlanTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Migration plan validation: ordered, unique, positive versions or
/// a typed failure at construction.
final class MigrationPlanTests: XCTestCase {
    private struct Stub: SchemaMigration {
        let version: Int
        var identifier: String { "stub-\(version)" }
        func migrate() throws {}
    }

    func testOrderedPlanIsAccepted() throws {
        let plan = try MigrationPlan(migrations: [
            Stub(version: 1), Stub(version: 2), Stub(version: 10),
        ])
        XCTAssertEqual(plan.versions, [1, 2, 10])
    }

    func testDuplicateVersionFails() {
        XCTAssertThrowsError(
            try MigrationPlan(migrations: [
                Stub(version: 1), Stub(version: 1),
            ])
        ) { error in
            XCTAssertEqual(
                error as? MigrationPlan.PlanError,
                .duplicateVersion(1))
        }
    }

    func testOutOfOrderPlanFails() {
        XCTAssertThrowsError(
            try MigrationPlan(migrations: [
                Stub(version: 2), Stub(version: 1),
            ])
        ) { error in
            XCTAssertEqual(
                error as? MigrationPlan.PlanError,
                .outOfOrder(1))
        }
    }

    func testNonPositiveVersionFails() {
        XCTAssertThrowsError(
            try MigrationPlan(migrations: [
                Stub(version: 0)
            ])
        ) { error in
            XCTAssertEqual(
                error as? MigrationPlan.PlanError,
                .nonPositiveVersion(0))
        }
    }
}
