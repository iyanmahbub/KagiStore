//
//  StagedIPARenamerTests.swift
//  KagiStoreTests
//
//  Copyright © 2027 KagiStore. All rights reserved.
//

import Foundation
import XCTest
@testable import KagiStore

final class StagedIPARenamerTests: XCTestCase {
    func testRenamesZIPToIPAAndPreservesBytes() throws {
        let root = try makeTemporaryDirectory()
        let source = root.appendingPathComponent("App.zip")
        let expected = Data("ipa payload".utf8)
        try expected.write(to: source)

        let renamed = try StagedIPARenamer.rename(source, toExtension: "ipa")

        XCTAssertEqual(renamed.pathExtension, "ipa")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: renamed), expected)
    }

    func testExistingIPAIsNotOverwritten() throws {
        let root = try makeTemporaryDirectory()
        let source = root.appendingPathComponent("App.zip")
        let existing = root.appendingPathComponent("App.ipa")
        let incomingBytes = Data("new ipa".utf8)
        let existingBytes = Data("existing ipa".utf8)
        try incomingBytes.write(to: source)
        try existingBytes.write(to: existing)

        let renamed = try StagedIPARenamer.rename(source, toExtension: "ipa")

        XCTAssertNotEqual(renamed, existing)
        XCTAssertTrue(renamed.lastPathComponent.hasPrefix("App-"))
        XCTAssertEqual(try Data(contentsOf: existing), existingBytes)
        XCTAssertEqual(try Data(contentsOf: renamed), incomingBytes)
    }

    func testAlreadyIPAIsReturnedWithoutMoving() throws {
        let root = try makeTemporaryDirectory()
        let source = root.appendingPathComponent("App.ipa")
        try Data("ipa payload".utf8).write(to: source)

        let renamed = try StagedIPARenamer.rename(source, toExtension: "ipa")

        XCTAssertEqual(renamed, source)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testMissingSourceFailsInsteadOfReturningAnImaginaryDestination() throws {
        let root = try makeTemporaryDirectory()
        let source = root.appendingPathComponent("missing.zip")

        XCTAssertThrowsError(try StagedIPARenamer.rename(source, toExtension: "ipa"))
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StagedIPARenamer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }
}
