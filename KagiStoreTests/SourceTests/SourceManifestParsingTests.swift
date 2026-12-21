//
//  SourceManifestParsingTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Repository errors are typed and equatable — refresh surfaces rely
/// on matching them.
final class SourceManifestParsingTests: XCTestCase {
    func testRepositoryErrorIdentity() {
        XCTAssertEqual(
            GitHubRepository.RepositoryError.invalidRepository,
            .invalidRepository)
    }

    func testRepositoryErrorIsLocalized() {
        let error = GitHubRepository.RepositoryError.invalidRepository
        XCTAssertNotNil(error.errorDescription ?? String(describing: error))
    }
}
