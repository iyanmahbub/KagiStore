//
//  AppleIDSessionRevocationManagerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import XCTest
@testable import KagiStoreKit

final class AppleIDSessionRevocationManagerTests: XCTestCase {
    func testInvalidationMakesPreviouslyCapturedGenerationStale() async {
        let manager = AppleIDSessionRevocationManager()
        let scope = "account:test-account"
        let captured = await manager.generation(for: scope)

        XCTAssertTrue(await manager.isCurrent(captured, for: scope))
        let next = await manager.invalidate(scope)

        XCTAssertEqual(next, captured &+ 1)
        XCTAssertFalse(await manager.isCurrent(captured, for: scope))
        XCTAssertTrue(await manager.isCurrent(next, for: scope))
    }

    func testInvalidatingOneAccountDoesNotInvalidateAnother() async {
        let manager = AppleIDSessionRevocationManager()
        let first = "account:first"
        let second = "account:second"
        let firstGeneration = await manager.generation(for: first)
        let secondGeneration = await manager.generation(for: second)

        await manager.invalidate(first)

        XCTAssertFalse(await manager.isCurrent(firstGeneration, for: first))
        XCTAssertTrue(await manager.isCurrent(secondGeneration, for: second))
    }

    func testAuditIdentifierDoesNotExposeScope() {
        let scope = "email:person@example.test"
        let identifier = AppleIDSessionRevocationManager.auditIdentifier(for: scope)

        XCTAssertEqual(identifier.count, 24)
        XCTAssertFalse(identifier.contains("person"))
        XCTAssertFalse(identifier.contains("@"))
    }
}
