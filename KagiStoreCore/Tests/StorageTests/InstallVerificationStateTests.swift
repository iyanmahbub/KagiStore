// Copyright (c) KagiStore. All rights reserved.

import Storage
import XCTest

final class InstallVerificationStateTests: XCTestCase {
    func testUnverifiedInstallKeepsSignedCopyAndShowsHomeScreenMessage() {
        XCTAssertTrue(InstallVerificationState.confirmed.canDeleteSignedCopy)
        XCTAssertFalse(InstallVerificationState.unverified.canDeleteSignedCopy)
        XCTAssertFalse(InstallVerificationState.failed.canDeleteSignedCopy)
        XCTAssertFalse(InstallVerificationState.cancelled.canDeleteSignedCopy)
        XCTAssertEqual(InstallVerificationState.unverified.userMessage, "Finished — check Home Screen")
    }
}
