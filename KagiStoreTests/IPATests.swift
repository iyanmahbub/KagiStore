//
//  IPATests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

/// Package archive safety at the app boundary: hostile paths never
/// escape, safe paths pass.
final class IPATests: XCTestCase {
    func testNormalBundlePathsAreSafe() {
        XCTAssertTrue(ArchivePathGuard.isSafe("Demo.app/Info.plist"))
        XCTAssertTrue(ArchivePathGuard.isSafe("Payload/Demo.app/MachO"))
    }

    func testTraversalAndAbsolutePathsAreRefused() {
        XCTAssertFalse(ArchivePathGuard.isSafe("../evil"))
        XCTAssertFalse(ArchivePathGuard.isSafe("Payload/../../evil"))
        XCTAssertFalse(ArchivePathGuard.isSafe("/etc/passwd"))
        XCTAssertFalse(ArchivePathGuard.isSafe(""))
        XCTAssertFalse(ArchivePathGuard.isSafe("~/secrets"))
    }
}
