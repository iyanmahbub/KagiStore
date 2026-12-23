//
//  JobCancellationTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Signing-job cancellation at the token level: the token starts live,
/// `cancel()` is idempotent, and `throwIfCancelled()` is the barrier
/// every stage checks before it touches disk.
///
/// Re-expresses the signing-cancellation scenarios — a cancelled token
/// must be observable and must throw at the barrier — against KagiStore's
/// `JobCancellationToken`. The heavier claim/barrier pipeline from the
/// reference suite is out of scope for KagiStore's simpler token (see the
/// risk plan's M3 divergence notes).
final class JobCancellationTests: XCTestCase {
    func testFreshTokenIsLive() {
        let token = JobCancellationToken()
        XCTAssertFalse(token.isCancelled)
        XCTAssertNoThrow(try token.throwIfCancelled())
    }

    func testCancelIsObservableAndThrowsAtTheBarrier() {
        let token = JobCancellationToken()
        token.cancel()
        XCTAssertTrue(token.isCancelled)
        XCTAssertThrowsError(try token.throwIfCancelled()) { error in
            XCTAssertTrue(
                error is CancellationError,
                "the barrier reports cooperative cancellation")
        }
    }

    func testBarrierPassesBeforeCancelAndFailsAfter() throws {
        let token = JobCancellationToken()
        try token.throwIfCancelled()  // stages run while the token is live
        token.cancel()
        XCTAssertThrowsError(try token.throwIfCancelled())
    }

    func testCancelIsIdempotent() {
        let token = JobCancellationToken()
        token.cancel()
        token.cancel()
        XCTAssertTrue(token.isCancelled)
        XCTAssertThrowsError(try token.throwIfCancelled())
    }

    func testEachTokenIsIndependent() {
        let first = JobCancellationToken()
        let second = JobCancellationToken()
        first.cancel()
        XCTAssertTrue(first.isCancelled)
        XCTAssertFalse(
            second.isCancelled,
            "cancelling one job must not cancel its neighbours")
    }
}
