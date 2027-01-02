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

        let initiallyCurrent = await manager.isCurrent(captured, for: scope)
        XCTAssertTrue(initiallyCurrent)
        let next = await manager.invalidate(scope)

        let oldIsCurrent = await manager.isCurrent(captured, for: scope)
        let newIsCurrent = await manager.isCurrent(next, for: scope)
        XCTAssertEqual(next, captured &+ 1)
        XCTAssertFalse(oldIsCurrent)
        XCTAssertTrue(newIsCurrent)
    }

    func testInvalidatingOneAccountDoesNotInvalidateAnother() async {
        let manager = AppleIDSessionRevocationManager()
        let first = "account:first"
        let second = "account:second"
        let firstGeneration = await manager.generation(for: first)
        let secondGeneration = await manager.generation(for: second)

        await manager.invalidate(first)

        let firstIsCurrent = await manager.isCurrent(firstGeneration, for: first)
        let secondIsCurrent = await manager.isCurrent(secondGeneration, for: second)
        XCTAssertFalse(firstIsCurrent)
        XCTAssertTrue(secondIsCurrent)
    }

    func testRevocationAuditRetainsOnlyHashedScopeAndBoundedHistory() async {
        let manager = AppleIDSessionRevocationManager()
        await manager.invalidate("email:person@example.test", reason: .accountRemoval)
        let events = await manager.recentAuditEvents()

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].reason, .accountRemoval)
        XCTAssertEqual(events[0].scopeFingerprint.count, 24)
        XCTAssertFalse(events[0].scopeFingerprint.contains("person"))
    }

    func testAuditIdentifierDoesNotExposeScope() {
        let scope = "email:person@example.test"
        let identifier = AppleIDSessionRevocationManager.auditIdentifier(for: scope)

        XCTAssertEqual(identifier.count, 24)
        XCTAssertFalse(identifier.contains("person"))
        XCTAssertFalse(identifier.contains("@"))
    }
}
