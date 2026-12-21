//
//  ExportCollisionTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStore

final class ExportCollisionTests: XCTestCase {
    func testExistingExportIsNeverSelectedAsTheNextDestination() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "ExportCollision-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let existing = directory.appendingPathComponent("signed-app.ipa")
        try Data("user export".utf8).write(to: existing)

        let next = EnvironmentDelivery.uniqueExportURL(
            named: "signed-app.ipa",
            in: directory)

        XCTAssertEqual(next.lastPathComponent, "signed-app-2.ipa")
        XCTAssertEqual(try Data(contentsOf: existing), Data("user export".utf8))
    }

    func testExportNameCannotEscapeDestinationDirectory() {
        let directory = FileManager.default.temporaryDirectory
        let destination = EnvironmentDelivery.uniqueExportURL(
            named: "../../elsewhere.ipa", in: directory)

        XCTAssertEqual(
            destination.deletingLastPathComponent().standardizedFileURL,
            directory.standardizedFileURL)
        XCTAssertEqual(destination.lastPathComponent, "elsewhere.ipa")
    }
}
