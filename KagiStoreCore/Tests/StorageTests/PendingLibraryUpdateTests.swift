// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class PendingLibraryUpdateTests: XCTestCase {
    func testMatchingIPAQueuesUntilInstalledAndSuccessfulInstallAdvancesBaseline() {
        let archive = URL(fileURLWithPath: "/tmp/update.ipa")
        let pending = PendingLibraryUpdate(
            archiveURL: archive,
            bundleIdentifier: "com.example.reader",
            version: "2.1",
            buildNumber: "42",
            buildIdentifier: "actions:run:88:artifact:9"
        )
        var state = LibraryUpdateQueueState(
            installedVersion: "2.0",
            installedBuildNumber: "30",
            installedBuildIdentifier: "actions:run:77:artifact:8"
        )
        XCTAssertFalse(state.queue(pending, installedBundleIdentifier: "com.example.other"))
        XCTAssertTrue(state.queue(pending, installedBundleIdentifier: "COM.EXAMPLE.READER"))
        XCTAssertEqual(state.pendingUpdate, pending)
        XCTAssertEqual(state.installedBuildIdentifier, "actions:run:77:artifact:8")

        let installed = state.markInstalled()
        XCTAssertEqual(installed, pending)
        XCTAssertNil(state.pendingUpdate)
        XCTAssertEqual(state.installedVersion, "2.1")
        XCTAssertEqual(state.installedBuildNumber, "42")
        XCTAssertEqual(state.installedBuildIdentifier, "actions:run:88:artifact:9")
    }

    func testRemovingQueuedUpdateLeavesInstalledBaselineUnchanged() {
        let pending = PendingLibraryUpdate(
            archiveURL: URL(fileURLWithPath: "/tmp/update.ipa"),
            bundleIdentifier: "com.example.reader",
            version: "2.1",
            buildIdentifier: "release:4:asset:5"
        )
        var state = LibraryUpdateQueueState(
            installedVersion: "2.0",
            installedBuildIdentifier: "release:3:asset:4",
            pendingUpdate: pending
        )
        state.removePendingUpdate()
        XCTAssertNil(state.pendingUpdate)
        XCTAssertEqual(state.installedVersion, "2.0")
        XCTAssertEqual(state.installedBuildIdentifier, "release:3:asset:4")
    }
}
