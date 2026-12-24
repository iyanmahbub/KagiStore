//
//  BundleSigningSupportTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class BundleSigningSupportTests: XCTestCase {
    func testInfoPlistBytesAreReadExactlyForCodeDirectoryBinding() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-signing-bundle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let expected = Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict/></plist>".utf8)
        try expected.write(to: directory.appendingPathComponent("Info.plist"))

        XCTAssertEqual(try BundleSigningSupport.infoPlistData(for: directory), expected)
    }

    func testMissingInfoPlistFailsClosedInsteadOfOmittingSpecialSlot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-signing-no-info-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertThrowsError(try BundleSigningSupport.infoPlistData(for: directory)) { error in
            guard case StoreError.signingFailed(let message) = error else {
                return XCTFail("Expected a signing failure, got \(error)")
            }
            XCTAssertTrue(message.contains("Info.plist"))
        }
    }
}
