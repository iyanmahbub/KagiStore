import XCTest
import KagiStoreKit

/// Job lifecycle at the app boundary: the same persistent state
/// machine the queue persists.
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
}
