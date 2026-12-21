//
//  ArchivePathGuardTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Hostile archive paths never escape their destination.
final class ArchivePathGuardTests: XCTestCase {
    func testSafePathsPass() {
        XCTAssertTrue(ArchivePathGuard.isSafe("Demo.app/Info.plist"))
        XCTAssertTrue(ArchivePathGuard.isSafe("a/b/c"))
    }

    func testTraversalIsRefused() {
        XCTAssertFalse(ArchivePathGuard.isSafe("../evil"))
        XCTAssertFalse(ArchivePathGuard.isSafe("Payload/../../evil"))
        XCTAssertFalse(ArchivePathGuard.isSafe("/etc/passwd"))
        XCTAssertFalse(ArchivePathGuard.isSafe(""))
        XCTAssertFalse(ArchivePathGuard.isSafe("~/secrets"))
        XCTAssertFalse(ArchivePathGuard.isSafe("back\\slash"))
    }
}
