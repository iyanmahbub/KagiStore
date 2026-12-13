// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class WorkspaceCleanerTests: XCTestCase {
    func testTemporaryMetricsAndCleanupOnlyTouchOwnedAgedItems() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("workspace-cleaner-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let owned = root.appendingPathComponent("KagiInspect-abandoned", isDirectory: true)
        let unrelated = root.appendingPathComponent("user-data", isDirectory: true)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)
        try Data("12345".utf8).write(to: owned.appendingPathComponent("partial.tmp"))
        try Data("keep".utf8).write(to: unrelated.appendingPathComponent("note.txt"))
        let oldDate = Date(timeIntervalSince1970: 1)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: owned.path)
        let now = Date.now
        let cleaner = WorkspaceCleaner(temporaryDirectory: root)

        XCTAssertEqual(
            cleaner.temporaryWorkspaceMetrics(now: now),
            WorkspaceCleaner.TemporaryWorkspaceMetrics(itemCount: 1, byteCount: 5)
        )
        let report = cleaner.cleanTemporaryWorkspace(now: now)
        XCTAssertEqual(report.removedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testWorkspaceFileCategoriesCoverArchivesAndSigningAssets() {
        XCTAssertEqual(WorkspaceFileCategory.classify(fileExtension: ".ipa"), .archive)
        XCTAssertEqual(WorkspaceFileCategory.classify(fileExtension: "dylib"), .tweak)
        XCTAssertEqual(WorkspaceFileCategory.classify(fileExtension: "mobileprovision"), .profile)
        XCTAssertEqual(WorkspaceFileCategory.classify(fileExtension: "kgbackup"), .backup)
        XCTAssertEqual(WorkspaceFileCategory.classify(fileExtension: "gpx"), .pairing)
    }
}
