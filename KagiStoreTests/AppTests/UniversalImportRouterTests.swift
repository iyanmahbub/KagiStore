//
//  UniversalImportRouterTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
import XCTest
@testable import KagiStore

final class UniversalImportRouterTests: XCTestCase {
    func testRoutesIPAAndTIPAThroughThePackagePipeline() {
        XCTAssertEqual(
            UniversalImportRouter.route(for: URL(fileURLWithPath: "/tmp/App.ipa")),
            .package)
        XCTAssertEqual(
            UniversalImportRouter.route(for: URL(fileURLWithPath: "/tmp/App.TIPA")),
            .package)
        XCTAssertEqual(
            UniversalImportRouter.route(for: URL(fileURLWithPath: "/tmp/App.ZIP")),
            .package)
    }

    func testRoutesSigningCredentialsAndOtherSupportedPayloads() {
        XCTAssertEqual(
            UniversalImportRouter.route(for: URL(fileURLWithPath: "/tmp/identity.p12")),
            .certificate)
        XCTAssertEqual(
            UniversalImportRouter.route(for: URL(fileURLWithPath: "/tmp/bari-export.bscert")),
            .certificate)
        XCTAssertEqual(
            UniversalImportRouter.route(for: URL(fileURLWithPath: "/tmp/issued.cer")),
            .unsupported)
        XCTAssertEqual(
            UniversalImportRouter.route(for: URL(fileURLWithPath: "/tmp/profile.mobileprovision")),
            .provisioningProfile)
        XCTAssertEqual(
            UniversalImportRouter.route(for: URL(fileURLWithPath: "/tmp/device.mobiledevicepairing")),
            .pairingRecord)
        XCTAssertEqual(
            UniversalImportRouter.route(for: URL(fileURLWithPath: "/tmp/tweak.dylib")),
            .tweak)
    }

    func testUnsupportedExtensionsAreRefusedBeforeReading() {
        XCTAssertEqual(
            UniversalImportRouter.route(for: URL(fileURLWithPath: "/tmp/unknown.bin")),
            .unsupported)
    }

    func testBoundedReadReturnsExactRegularFileBytes() throws {
        let root = try makeTemporaryDirectory()
        let source = root.appendingPathComponent("sample.ipa")
        let expected = Data("package fixture".utf8)
        try expected.write(to: source)

        XCTAssertEqual(
            try UniversalImportRouter.readBoundedData(of: source, maximumSize: 64),
            expected)
    }

    func testBoundedReadRejectsOversizedFile() throws {
        let root = try makeTemporaryDirectory()
        let source = root.appendingPathComponent("large.tipa")
        try Data(repeating: 0x41, count: 65).write(to: source)

        XCTAssertThrowsError(
            try UniversalImportRouter.readBoundedData(of: source, maximumSize: 64)
        ) { error in
            XCTAssertEqual(error as? UniversalImportError, .tooLarge)
        }
    }

    func testBoundedReadRejectsDirectories() throws {
        let root = try makeTemporaryDirectory()
        XCTAssertThrowsError(
            try UniversalImportRouter.readBoundedData(of: root, maximumSize: 64)
        ) { error in
            XCTAssertEqual(error as? UniversalImportError, .notAFile)
        }
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UniversalImportRouter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }
}
