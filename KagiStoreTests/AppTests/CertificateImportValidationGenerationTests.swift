//
//  CertificateImportValidationGenerationTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import XCTest
@testable import KagiStore

final class CertificateImportValidationGenerationTests: XCTestCase {
    func testStartingANewerValidationInvalidatesEarlierResult() {
        var generation = CertificateImportValidationGeneration()

        let first = generation.begin()
        let second = generation.begin()

        XCTAssertFalse(generation.isCurrent(first))
        XCTAssertTrue(generation.isCurrent(second))
    }

    func testLatestValidationRemainsCurrentUntilAnotherBegins() {
        var generation = CertificateImportValidationGeneration()

        let current = generation.begin()

        XCTAssertTrue(generation.isCurrent(current))
    }

    func testClearingSelectionCanInvalidatePendingValidation() {
        var generation = CertificateImportValidationGeneration()

        let pending = generation.begin()
        _ = generation.begin()  // The empty-selection validation supersedes it.

        XCTAssertFalse(generation.isCurrent(pending))
    }
}
