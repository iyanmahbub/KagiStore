//
//  DownloadQueueTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Download state progress math.
final class DownloadQueueTests: XCTestCase {
    func testFractionNeedsBothNumbers() {
        XCTAssertEqual(
            DownloadState.running(received: 5, total: 10).fraction,
            0.5)
        XCTAssertNil(DownloadState.running(received: 5, total: nil).fraction)
        XCTAssertNil(DownloadState.queued.fraction)
    }

    func testStatesAreEquatable() {
        XCTAssertEqual(DownloadState.queued, .queued)
        XCTAssertNotEqual(DownloadState.cancelled, .queued)
    }
}
