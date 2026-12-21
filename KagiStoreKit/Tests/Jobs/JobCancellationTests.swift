//
//  JobCancellationTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Cancellation flag semantics.
final class JobCancellationTests: XCTestCase {
    func testStartsActiveAndThrowsAfterCancel() throws {
        let token = JobCancellationToken()
        XCTAssertFalse(token.isCancelled)
        XCTAssertNoThrow(try token.throwIfCancelled())
        token.cancel()
        XCTAssertTrue(token.isCancelled)
        XCTAssertThrowsError(try token.throwIfCancelled()) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testRepeatedCancelIsSafe() {
        let token = JobCancellationToken()
        token.cancel()
        token.cancel()
        XCTAssertTrue(token.isCancelled)
    }
}
