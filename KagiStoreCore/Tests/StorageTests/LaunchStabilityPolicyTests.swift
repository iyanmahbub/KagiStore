// Copyright (c) KagiStore. All rights reserved.

import XCTest
@testable import Storage

final class LaunchStabilityPolicyTests: XCTestCase {
    func testSafeRecoveryStartsAfterTwoUnstableLaunches() {
        XCTAssertFalse(LaunchStabilityPolicy.requiresRecovery(consecutiveUnstableLaunches: 0))
        XCTAssertFalse(LaunchStabilityPolicy.requiresRecovery(consecutiveUnstableLaunches: 1))
        XCTAssertTrue(LaunchStabilityPolicy.requiresRecovery(consecutiveUnstableLaunches: 2))
        XCTAssertTrue(LaunchStabilityPolicy.requiresRecovery(consecutiveUnstableLaunches: 3))
    }

    func testStableLaunchWindowIsFiveSeconds() {
        XCTAssertEqual(LaunchStabilityPolicy.stableLaunchDurationSeconds, 5)
    }
}
