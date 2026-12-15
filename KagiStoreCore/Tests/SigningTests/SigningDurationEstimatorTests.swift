// Copyright (c) KagiStore. All rights reserved.

import XCTest
@testable import Signing

final class SigningDurationEstimatorTests: XCTestCase {
    func testEstimateIsDeterministicAndBasedOnArchiveByteCount() {
        XCTAssertEqual(SigningDurationEstimator.estimateSeconds(forByteCount: 0), 12)
        XCTAssertEqual(SigningDurationEstimator.estimateSeconds(forByteCount: 1), 16)
        XCTAssertEqual(SigningDurationEstimator.estimateSeconds(forByteCount: 5 * 1_024 * 1_024), 16)
        XCTAssertEqual(SigningDurationEstimator.estimateSeconds(forByteCount: 5 * 1_024 * 1_024 + 1), 20)
        XCTAssertEqual(SigningDurationEstimator.displayEstimate(forByteCount: 0), "About 12 seconds")
        XCTAssertEqual(SigningDurationEstimator.displayEstimate(forByteCount: 20 * 1_024 * 1_024), "About 28 seconds")
    }

    func testEstimateIsCappedForVeryLargeArchives() {
        XCTAssertEqual(SigningDurationEstimator.estimateSeconds(forByteCount: .max), 3_600)
        XCTAssertEqual(SigningDurationEstimator.displayEstimate(forByteCount: .max), "About 60 minutes")
    }
}
