// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest

final class InstallVerificationStateTests: XCTestCase {
    func testOnlyConfirmedInstallDeletesSignedCopy() throws {
        for state in [InstallVerificationState.unverified, .failed, .cancelled] {
            let signedCopy = FileManager.default.temporaryDirectory
                .appendingPathComponent("signed-\(UUID().uuidString).ipa")
            try Data("signed".utf8).write(to: signedCopy)
            if state.canDeleteSignedCopy { try FileManager.default.removeItem(at: signedCopy) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: signedCopy.path), "\(state) must retain the archive")
            try FileManager.default.removeItem(at: signedCopy)
        }

        let confirmedCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("signed-\(UUID().uuidString).ipa")
        try Data("signed".utf8).write(to: confirmedCopy)
        if InstallVerificationState.confirmed.canDeleteSignedCopy { try FileManager.default.removeItem(at: confirmedCopy) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: confirmedCopy.path))
    }

    func testUnverifiedInstallShowsHomeScreenMessage() {
        XCTAssertEqual(InstallVerificationState.unverified.userMessage, "Finished — check Home Screen")
    }
}
