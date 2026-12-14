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

    func testFreeUpSpacePreservesActiveJobPathsAndRemovesFinishedScratch() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("free-space-protection-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let activeJob = root.appendingPathComponent("KagiStore-ActiveSign", isDirectory: true)
        let finishedJob = root.appendingPathComponent("KagiInspect-Finished", isDirectory: true)
        try FileManager.default.createDirectory(at: activeJob, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: finishedJob, withIntermediateDirectories: true)
        let activeArchive = activeJob.appendingPathComponent("signed.ipa")
        try Data("active".utf8).write(to: activeArchive)
        try Data("finished".utf8).write(to: finishedJob.appendingPathComponent("scratch.tmp"))
        let oldDate = Date(timeIntervalSince1970: 1)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: activeJob.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: finishedJob.path)

        let report = WorkspaceCleaner(temporaryDirectory: root, minimumAge: 0)
            .cleanTemporaryWorkspace(protecting: [activeArchive])

        XCTAssertEqual(report.removedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeArchive.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: finishedJob.path))
    }

    func testFreeUpSpaceWaitsForActiveSigningAndInstallJobs() {
        XCTAssertTrue(FreeSpaceCleanupPolicy.mayRun(activeSigningOperationCount: 0))
        XCTAssertFalse(FreeSpaceCleanupPolicy.mayRun(activeSigningOperationCount: 1))
        XCTAssertFalse(FreeSpaceCleanupPolicy.mayRun(activeSigningOperationCount: 2))
    }

    func testWorkspaceFileCategoriesCoverArchivesAndSigningAssets() {
        XCTAssertEqual(WorkspaceFileCategory.classify(fileExtension: ".ipa"), .archive)
        XCTAssertEqual(WorkspaceFileCategory.classify(fileExtension: "dylib"), .tweak)
        XCTAssertEqual(WorkspaceFileCategory.classify(fileExtension: "mobileprovision"), .profile)
        XCTAssertEqual(WorkspaceFileCategory.classify(fileExtension: "kgbackup"), .backup)
        XCTAssertEqual(WorkspaceFileCategory.classify(fileExtension: "gpx"), .pairing)
    }
}
