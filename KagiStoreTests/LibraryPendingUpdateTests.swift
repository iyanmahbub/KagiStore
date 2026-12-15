// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStore
import Storage

final class LibraryPendingUpdateTests: XCTestCase {
    func testPendingIPAKeepsUpdateActionStateUntilCleared() throws {
        let documents = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
        let filename = "pending-\(UUID().uuidString).ipa"
        let archive = documents.appendingPathComponent(filename)
        try Data([0x49, 0x50, 0x41]).write(to: archive)
        defer { try? FileManager.default.removeItem(at: archive) }

        let relativePath = try XCTUnwrap(LibraryArchiveURLResolver.relativePath(for: archive))
        let app = StoredLibraryApp(
            name: "Reader",
            bundleIdentifier: "com.example.reader",
            version: "2.0",
            originKind: "signed",
            pendingUpdateArchiveRelativePath: relativePath,
            pendingUpdateVersion: "2.1",
            pendingUpdateBuildNumber: "42",
            pendingUpdateIdentifier: "actions:run:88:artifact:9"
        )
        XCTAssertTrue(app.hasPendingUpdate)
        XCTAssertEqual(app.pendingUpdateVersion, "2.1")

        app.clearPendingUpdate()

        XCTAssertFalse(app.hasPendingUpdate)
        XCTAssertNil(app.pendingUpdateVersion)
        XCTAssertNil(app.pendingUpdateIdentifier)
    }
}
