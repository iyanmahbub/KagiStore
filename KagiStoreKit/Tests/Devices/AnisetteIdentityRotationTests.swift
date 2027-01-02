//
//  AnisetteIdentityRotationTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// `-29004` rotates identities, `-20970` never does, and the loop is bounded.
final class AnisetteIdentityRotationTests: XCTestCase {
    func testTheDocumentedCodesAreClassified() {
        XCTAssertEqual(
            AnisetteIdentityRotation.Failure.classify(code: -29004), .identityRejected)
        XCTAssertEqual(
            AnisetteIdentityRotation.Failure.classify(code: -20970),
            .clientHeadersRequired)
        XCTAssertEqual(
            AnisetteIdentityRotation.Failure.classify(code: -20101), .other(code: -20101))
        XCTAssertEqual(AnisetteIdentityRotation.Failure.classify(code: nil), .other(code: nil))
        XCTAssertEqual(AnisetteIdentityRotation.identitiesPerServer, 20)
        XCTAssertEqual(AnisetteIdentityRotation.identityRejectedCode, -29004)
        XCTAssertEqual(AnisetteIdentityRotation.clientHeadersRequiredCode, -20970)
    }

    func testARejectedIdentityRotatesOnTheSameServer() {
        let step = AnisetteIdentityRotation.next(
            after: .identityRejected, ledger: .initial, budget: .init())
        XCTAssertEqual(step, .rotateIdentity(next: 2, serverIndex: 0))
        XCTAssertTrue(step.isRetry)
    }

    func testTwentyIdentitiesAreTheBudgetOnOneServer() {
        var ledger = AnisetteIdentityRotation.Ledger.initial
        var rotations = 0
        while true {
            let step = AnisetteIdentityRotation.next(
                after: .identityRejected, ledger: ledger, budget: .init(servers: 1))
            guard case .rotateIdentity = step else {
                XCTAssertEqual(step, .stop(.identitiesExhausted(serverIndex: 0)))
                break
            }
            ledger = AnisetteIdentityRotation.advance(ledger, step: step)
            rotations += 1
            XCTAssertLessThanOrEqual(rotations, 25, "the loop must be bounded")
        }
        // The first identity is the one that already failed, so nineteen more
        // bring the total to the documented twenty.
        XCTAssertEqual(rotations, 19)
        XCTAssertEqual(ledger.identitiesUsed, 20)
    }

    func testTheClientCanMoveToASecondServer() {
        let spent = AnisetteIdentityRotation.Ledger(serverIndex: 0, identitiesUsed: 20)
        let step = AnisetteIdentityRotation.next(
            after: .identityRejected, ledger: spent, budget: .init(servers: 2))
        XCTAssertEqual(step, .moveToServer(serverIndex: 1))
        let next = AnisetteIdentityRotation.advance(spent, step: step)
        XCTAssertEqual(next, AnisetteIdentityRotation.Ledger(serverIndex: 1, identitiesUsed: 1))
    }

    func testEveryServerSpentIsReportedAsSuch() {
        let last = AnisetteIdentityRotation.Ledger(serverIndex: 1, identitiesUsed: 20)
        XCTAssertEqual(
            AnisetteIdentityRotation.next(
                after: .identityRejected, ledger: last, budget: .init(servers: 2)),
            .stop(.serversExhausted))
    }

    func testWrongClientHeadersStopImmediately() {
        let step = AnisetteIdentityRotation.next(
            after: .clientHeadersRequired, ledger: .initial, budget: .init(servers: 4))
        XCTAssertEqual(step, .stop(.clientHeadersRequired))
        XCTAssertFalse(step.isRetry)
        if case .stop(let stop) = step {
            XCTAssertTrue(stop.recovery.contains("headers"), stop.recovery)
        }
    }

    func testAnyOtherCodeStopsWithoutRetrying() {
        let step = AnisetteIdentityRotation.next(
            after: .other(code: -20101), ledger: .initial, budget: .init(servers: 4))
        XCTAssertEqual(step, .stop(.unrecoverable(code: -20101)))
        XCTAssertFalse(step.isRetry)
    }

    func testAStopDoesNotAdvanceTheLedger() {
        let ledger = AnisetteIdentityRotation.Ledger(serverIndex: 1, identitiesUsed: 7)
        let advanced = AnisetteIdentityRotation.advance(
            ledger, step: .stop(.serversExhausted))
        XCTAssertEqual(advanced, ledger)
    }

    func testABudgetCannotBeZero() {
        let budget = AnisetteIdentityRotation.Budget(identitiesPerServer: 0, servers: 0)
        XCTAssertEqual(budget.identitiesPerServer, 1)
        XCTAssertEqual(budget.servers, 1)
        let ledger = AnisetteIdentityRotation.Ledger(serverIndex: -3, identitiesUsed: 0)
        XCTAssertEqual(ledger.serverIndex, 0)
        XCTAssertEqual(ledger.identitiesUsed, 1)
    }

    func testEveryStopExplainsItself() {
        for stop in [
            AnisetteIdentityRotation.Stop.identitiesExhausted(serverIndex: 0),
            .serversExhausted,
            .clientHeadersRequired,
            .unrecoverable(code: -1),
            .unrecoverable(code: nil),
        ] {
            XCTAssertFalse(stop.title.isEmpty)
            XCTAssertFalse(stop.recovery.isEmpty)
        }
    }
}
