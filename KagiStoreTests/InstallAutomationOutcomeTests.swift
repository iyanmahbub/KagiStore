// Copyright (c) KagiStore. All rights reserved.

import Storage
import XCTest

final class InstallAutomationOutcomeTests: XCTestCase {
    func testSignedLibraryCopyDeletionRequiresConfirmedInstall() {
        XCTAssertTrue(InstallVerificationState.confirmed.canDeleteSignedCopy)
        XCTAssertFalse(InstallVerificationState.unverified.canDeleteSignedCopy)
        XCTAssertFalse(InstallVerificationState.failed.canDeleteSignedCopy)
        XCTAssertFalse(InstallVerificationState.cancelled.canDeleteSignedCopy)
        XCTAssertEqual(InstallVerificationState.unverified.userMessage, "Finished — check Home Screen")
    }

    func testExportNameUsesAppSafeFilenamePolicy() {
        XCTAssertEqual(
            IPAExportFilename.make(name: "Example/App", version: "1:2"),
            "Example-App 1-2.ipa"
        )
    }
}
