// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStoreNetwork

@MainActor
final class DownloadQueueStateTests: XCTestCase {
    func testQueueStatesAndResumeProgressAreSendableCodableValues() throws {
        let url = try XCTUnwrap(URL(string: "https://example.test/app.ipa"))
        var download = ManagedDownload(name: "Example", remoteURL: url, status: .wifiDeferred)
        XCTAssertEqual(download.status, .wifiDeferred)

        download.status = .queued
        download.status = .downloading
        download.bytesReceived = 2_000_000
        download.totalBytes = 10_000_000
        download.status = .signingOnly
        XCTAssertEqual(download.status, .signingOnly)
        download.status = .completed

        let restored = try JSONDecoder().decode(
            ManagedDownload.self,
            from: JSONEncoder().encode(download)
        )
        XCTAssertEqual(restored.status, .completed)
        XCTAssertEqual(restored.bytesReceived, 2_000_000)
    }

    func testSpeedETAAndByteProgressPresentation() throws {
        let url = try XCTUnwrap(URL(string: "https://example.test/app.ipa"))
        var download = ManagedDownload(name: "Example", remoteURL: url, status: .downloading)
        download.bytesReceived = 5_000_000
        download.totalBytes = 10_000_000
        download.bytesPerSecond = 1_250_000
        download.estimatedSecondsRemaining = 90

        XCTAssertEqual(download.progress, 0.5)
        XCTAssertEqual(download.etaDescription, "1m 30s")
        XCTAssertTrue(download.speedDescription.contains("/s"))
    }

    func testConcurrentTransferLimitClampsToOneThroughThree() throws {
        let suiteName = "download-queue.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let manager = DownloadManager(defaults: defaults, maximumConcurrentDownloads: 8,
                                      usesBackgroundSession: false)
        XCTAssertEqual(manager.maximumConcurrentDownloads, 3)

        manager.setMaximumConcurrentDownloads(0)
        XCTAssertEqual(manager.maximumConcurrentDownloads, 1)
        manager.setMaximumConcurrentDownloads(3)
        XCTAssertEqual(manager.maximumConcurrentDownloads, 3)
        manager.setMaximumConcurrentDownloads(8)
        XCTAssertEqual(manager.maximumConcurrentDownloads, 3)
    }

    func testMirrorFallbackAdvancesInOrderAndClearsPartialProgress() throws {
        let primary = try XCTUnwrap(URL(string: "https://primary.test/app.ipa"))
        let firstMirror = try XCTUnwrap(URL(string: "https://mirror-one.test/app.ipa"))
        let secondMirror = try XCTUnwrap(URL(string: "https://mirror-two.test/app.ipa"))
        var download = ManagedDownload(
            name: "Example",
            remoteURL: primary,
            fallbackURLs: [firstMirror, secondMirror],
            expectedBytes: 8_000_000
        )
        download.status = .failed
        download.bytesReceived = 500_000

        XCTAssertTrue(download.advanceToFallback())
        XCTAssertEqual(download.remoteURL, firstMirror)
        XCTAssertEqual(download.status, .queued)
        XCTAssertEqual(download.bytesReceived, 0)
        XCTAssertNil(download.totalBytes)
        XCTAssertTrue(download.advanceToFallback())
        XCTAssertEqual(download.remoteURL, secondMirror)
        XCTAssertFalse(download.advanceToFallback())

        download.status = .failed
        download.errorMessage = "Server unavailable"
        download.bytesReceived = 900_000
        download.resetForRetry()
        XCTAssertEqual(download.remoteURL, primary)
        XCTAssertEqual(download.fallbackURLs, [firstMirror, secondMirror])
        XCTAssertEqual(download.status, .queued)
        XCTAssertNil(download.errorMessage)
        XCTAssertEqual(download.bytesReceived, 0)
    }
}
