// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest
@testable import KagiStoreNetwork

final class DownloadQueueFormattingTests: XCTestCase {
    func testLiveTransferSpeedETAAndStatusLabels() {
        var download = ManagedDownload(
            name: "Sample Game",
            remoteURL: URL(string: "https://example.invalid/sample.ipa")!,
            status: .downloading,
            expectedBytes: 4_000_000
        )
        download.bytesPerSecond = 1_000_000
        download.estimatedSecondsRemaining = 125

        XCTAssertTrue(download.speedDescription.contains("/s"))
        XCTAssertEqual(download.etaDescription, "2m 5s")
        XCTAssertTrue(download.statusLine.contains("2m 5s left"))
    }

    func testCleanupGuardBlocksSigningAndCleanerProtectsQueuedDownloadPath() throws {
        XCTAssertTrue(FreeSpaceCleanupPolicy.mayRun(activeSigningOperationCount: 0))
        XCTAssertFalse(FreeSpaceCleanupPolicy.mayRun(activeSigningOperationCount: 1))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KagiStore-cleanup-test-\(UUID())")
        let protectedWorkspace = root.appendingPathComponent("KagiStore-queued")
        try FileManager.default.createDirectory(at: protectedWorkspace, withIntermediateDirectories: true)
        let stagedFile = protectedWorkspace.appendingPathComponent("queued.ipa")
        try Data("pending transfer".utf8).write(to: stagedFile)
        defer { try? FileManager.default.removeItem(at: root) }

        let report = WorkspaceCleaner(temporaryDirectory: root, minimumAge: 0)
            .cleanTemporaryWorkspace(protecting: [stagedFile])

        XCTAssertEqual(report.removedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedFile.path))
    }
}
