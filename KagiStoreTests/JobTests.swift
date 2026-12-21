//
//  JobTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

/// Job lifecycle at the app boundary: the same persistent state
/// machine the queue persists.
///
/// The machine also encodes the one-lease rule: a job enters
/// `running` from `preparing` only, holds it until it leaves, and the
/// terminal states absorb every request.
final class JobTests: XCTestCase {
    func testHappyPathReachesCompleted() {
        var state = JobState.queued
        for next in JobState.progressPath.dropFirst() {
            XCTAssertTrue(state.canTransition(to: next))
            state = next
        }
        XCTAssertEqual(state, .completed)
        XCTAssertTrue(state.isTerminal)
    }

    func testFailureParksForRetry() {
        XCTAssertTrue(JobState.running.canTransition(to: .failed))
        XCTAssertTrue(JobState.failed.canTransition(to: .retryPending))
        XCTAssertTrue(JobState.retryPending.canTransition(to: .queued))
        XCTAssertFalse(JobState.failed.canTransition(to: .running))
    }

    /// Every pair, so a future edit cannot quietly widen or narrow
    /// the machine.
    private static let allowed: Set<String> = [
        "queued>preparing", "queued>cancelled",
        "preparing>running", "preparing>failed",
        "preparing>interrupted", "preparing>cancelled",
        "running>verifying", "running>failed",
        "running>interrupted", "running>cancelled",
        "verifying>completed", "verifying>failed",
        "verifying>interrupted", "verifying>cancelled",
        "failed>retryPending", "failed>cancelled",
        "retryPending>queued", "retryPending>cancelled",
        "interrupted>queued", "interrupted>retryPending",
        "interrupted>cancelled",
    ]

    func testTransitionMatrixIsExactlyTheDocumentedOne() {
        for from in JobState.allCases {
            for to in JobState.allCases {
                let expected = Self.allowed
                    .contains("\(from.rawValue)>\(to.rawValue)")
                XCTAssertEqual(
                    from.canTransition(to: to), expected,
                    "\(from.rawValue) → \(to.rawValue)")
            }
        }
    }

    func testTerminalStatesAbsorbEveryRequest() {
        for terminal in [JobState.completed, .cancelled] {
            XCTAssertTrue(terminal.isTerminal)
            for to in JobState.allCases {
                XCTAssertFalse(
                    terminal.canTransition(to: to),
                    "\(terminal.rawValue) must not leave \(to.rawValue)")
            }
        }
    }

    func testRunningIsLeasedFromPreparingOnly() {
        // One way in …
        XCTAssertTrue(JobState.preparing.canTransition(to: .running))
        for from in JobState.allCases where from != .preparing {
            XCTAssertFalse(
                from.canTransition(to: .running),
                "\(from.rawValue) must not lease running")
        }
        // … and no re-entry once held or released.
        XCTAssertFalse(JobState.running.canTransition(to: .running))
        XCTAssertFalse(JobState.running.canTransition(to: .queued))
        XCTAssertFalse(JobState.running.canTransition(to: .preparing))
        XCTAssertFalse(JobState.failed.canTransition(to: .running))
        XCTAssertFalse(JobState.retryPending.canTransition(to: .running))
        XCTAssertFalse(JobState.interrupted.canTransition(to: .running))
    }

    func testResumePathsAreTheDocumentedParks() {
        XCTAssertTrue(
            JobState.interrupted.canTransition(to: .queued),
            "an interrupted run resumes into the queue")
        XCTAssertTrue(JobState.retryPending.canTransition(to: .queued))
        XCTAssertFalse(JobState.completed.canTransition(to: .queued))
        XCTAssertFalse(JobState.cancelled.canTransition(to: .queued))
    }
}
