//
//  JobStateTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// The job lifecycle contract: happy path forward, unhappy paths
/// recoverable, terminals terminal.
final class JobStateTests: XCTestCase {
    func testHappyPathAdvancesInOrder() {
        let path = JobState.progressPath
        XCTAssertEqual(
            path,
            [
                .queued, .preparing, .running,
                .verifying, .completed,
            ])
        for (state, next) in zip(path, path.dropFirst()) {
            XCTAssertTrue(
                state.canTransition(to: next),
                "\(state.rawValue) should reach \(next.rawValue)")
        }
    }

    func testCompletedAndCancelledAreTerminal() {
        for terminal in [JobState.completed, .cancelled] {
            XCTAssertTrue(terminal.isTerminal)
            for other in JobState.allCases where other != terminal {
                XCTAssertFalse(
                    terminal.canTransition(to: other),
                    "\(terminal.rawValue) must not leave for \(other.rawValue)")
            }
        }
        for state in JobState.allCases
        where state != .completed && state != .cancelled {
            XCTAssertFalse(state.isTerminal)
        }
    }

    func testFailureParksAndRequeues() {
        XCTAssertTrue(JobState.running.canTransition(to: .failed))
        XCTAssertTrue(JobState.failed.canTransition(to: .retryPending))
        XCTAssertTrue(JobState.retryPending.canTransition(to: .queued))
        XCTAssertTrue(JobState.interrupted.canTransition(to: .queued))
        XCTAssertFalse(
            JobState.failed.canTransition(to: .running),
            "a failed job requeues first; it never resumes mid-run")
    }

    func testNoBackwardJumpsOnTheHappyPath() {
        XCTAssertFalse(JobState.running.canTransition(to: .preparing))
        XCTAssertFalse(JobState.verifying.canTransition(to: .running))
        XCTAssertFalse(JobState.completed.canTransition(to: .queued))
    }
}
