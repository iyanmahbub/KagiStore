//
//  AppleIDSignInProgressTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import XCTest
@testable import KagiStoreKit

final class AppleIDSignInProgressTests: XCTestCase {
    func testSixStagesAdvanceStrictlyInOrder() {
        var progress = AppleIDSignInProgress()
        XCTAssertFalse(progress.start(.appleIDAuthentication))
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
        XCTAssertEqual(progress.failActiveStage(message: "Apple rejected the credentials."), .appleIDAuthentication)
        XCTAssertEqual(progress.status(for: .appleIDAuthentication), .failed)
        XCTAssertEqual(progress.failureMessage(for: .appleIDAuthentication), "Apple rejected the credentials.")
        XCTAssertFalse(progress.start(.twoFactorSecurityCheck))

        progress.reset()
        XCTAssertTrue(AppleIDSignInStage.allCases.allSatisfy { progress.status(for: $0) == .pending })
        XCTAssertTrue(AppleIDSignInStage.allCases.allSatisfy { progress.failureMessage(for: $0) == nil })
        XCTAssertFalse(progress.hasFailure)
        XCTAssertTrue(progress.start(.deviceIdentityVerification))
        XCTAssertEqual(progress.percentage, 0)
    }

    func testFailureBeforeFirstStageIsBoundToDeviceIdentityStage() {
        var progress = AppleIDSignInProgress()
        XCTAssertEqual(progress.failActiveStage(message: "Invalid server URL."), .deviceIdentityVerification)
        XCTAssertEqual(progress.failureMessage(for: .deviceIdentityVerification), "Invalid server URL.")
        XCTAssertNil(progress.failureMessage(for: .appleIDAuthentication))
    }

    func testTwoFactorChallengeStageCanOnlyAdvanceAfterAuthentication() {
        var progress = AppleIDSignInProgress()
        XCTAssertFalse(progress.start(.twoFactorSecurityCheck))
        XCTAssertTrue(progress.start(.deviceIdentityVerification))
        XCTAssertTrue(progress.complete(.deviceIdentityVerification))
        XCTAssertTrue(progress.start(.appleIDAuthentication))
        XCTAssertTrue(progress.complete(.appleIDAuthentication))
        XCTAssertTrue(progress.start(.twoFactorSecurityCheck))
        XCTAssertEqual(progress.activeStage, .twoFactorSecurityCheck)
        XCTAssertTrue(progress.complete(.twoFactorSecurityCheck))
        XCTAssertTrue(progress.start(.developerSessionAuthorization))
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

    func testIdleProgressHasNoActivityUntilAStageStarts() {
        var progress = AppleIDSignInProgress()
        XCTAssertFalse(progress.hasActivity)

        XCTAssertTrue(progress.start(.deviceIdentityVerification))
        XCTAssertTrue(progress.hasActivity)
    }

    func testFailureBeforeAnyStageStartsStillRevealsTheProgressCard() {
        var progress = AppleIDSignInProgress()

        progress.failActiveStage(message: "Invalid server URL.")

        XCTAssertTrue(progress.hasFailure)
        XCTAssertTrue(progress.hasActivity)
    }

    func testResetReturnsToAnIdleCardAndFinishedProgressStaysVisible() {
        var progress = AppleIDSignInProgress()
        for stage in AppleIDSignInStage.allCases {
            progress.start(stage)
            progress.complete(stage)
        }
        XCTAssertTrue(progress.isComplete)
        XCTAssertTrue(progress.hasActivity)

        progress.reset()

        XCTAssertFalse(progress.hasActivity)
    }
}
