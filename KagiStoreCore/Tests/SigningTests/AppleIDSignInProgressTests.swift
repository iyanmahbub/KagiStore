// Copyright (c) KagiStore. All rights reserved.

import XCTest
@testable import Signing

final class AppleIDSignInProgressTests: XCTestCase {
    func testSixStagesAdvanceStrictlyInOrder() {
        var progress = AppleIDSignInProgress()
        for stage in AppleIDSignInStage.allCases {
            XCTAssertTrue(progress.start(stage))
            XCTAssertEqual(progress.activeStage, stage)
            XCTAssertTrue(progress.complete(stage))
        }

        XCTAssertTrue(progress.isComplete)
        XCTAssertEqual(progress.percentage, 100)
        XCTAssertEqual(progress.completedCount, 6)
    }

    func testFailedAttemptResetsAllStagesForRetry() {
        var progress = AppleIDSignInProgress()
        XCTAssertTrue(progress.start(.deviceIdentityVerification))
        XCTAssertTrue(progress.complete(.deviceIdentityVerification))
        XCTAssertTrue(progress.start(.appleIDAuthentication))
        XCTAssertEqual(progress.failActiveStage(), .appleIDAuthentication)
        XCTAssertEqual(progress.status(for: .appleIDAuthentication), .failed)
        XCTAssertFalse(progress.start(.twoFactorSecurityCheck))

        progress.reset()
        XCTAssertTrue(AppleIDSignInStage.allCases.allSatisfy { progress.status(for: $0) == .pending })
        XCTAssertTrue(progress.start(.deviceIdentityVerification))
        XCTAssertEqual(progress.percentage, 0)
    }

    func testOptionalTwoFactorStageCanCompleteWithoutChallenge() {
        var progress = AppleIDSignInProgress()
        XCTAssertTrue(progress.start(.deviceIdentityVerification))
        XCTAssertTrue(progress.complete(.deviceIdentityVerification))
        XCTAssertTrue(progress.start(.appleIDAuthentication))
        XCTAssertTrue(progress.complete(.appleIDAuthentication))
        XCTAssertTrue(progress.complete(.twoFactorSecurityCheck))
        XCTAssertTrue(progress.start(.developerSessionAuthorization))
    }
}
