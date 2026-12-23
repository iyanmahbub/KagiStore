//
//  SafeDirectoryImporterTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class SafeDirectoryImporterTests: XCTestCase {
    private var root: URL!
    private var source: URL!
    private var destination: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("directory-import-\(UUID().uuidString)", isDirectory: true)
        source = root.appendingPathComponent("Archive", isDirectory: true)
        destination = root.appendingPathComponent("Workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testCopiesNestedDirectoryAndUsesANonOverwritingName() throws {
        let nested = source.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("first".utf8).write(to: nested.appendingPathComponent("note.txt"))

        let first = try SafeDirectoryImporter.copy(
            from: source, to: destination, maximumSize: 1_024)
        let second = try SafeDirectoryImporter.copy(
            from: source, to: destination, maximumSize: 1_024)

        XCTAssertEqual(first.lastPathComponent, "Archive")
        XCTAssertEqual(second.lastPathComponent, "Archive (2)")
        XCTAssertEqual(
            try Data(contentsOf: first.appendingPathComponent("Documents/note.txt")),
            Data("first".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRejectsSymbolicLinkAndRollsBackPartialCopy() throws {
        let nested = source.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("copy me first".utf8).write(to: nested.appendingPathComponent("note.txt"))
        let external = root.appendingPathComponent("outside.txt")
        try Data("private".utf8).write(to: external)
        try FileManager.default.createSymbolicLink(
            at: source.appendingPathComponent("escape"),
            withDestinationURL: external)

        XCTAssertThrowsError(
            try SafeDirectoryImporter.copy(
                from: source, to: destination, maximumSize: 1_024)
        ) { error in
            XCTAssertEqual(
                error as? SafeDirectoryImporter.ImportError,
                .symbolicLinkOrSpecialFile)
        }
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(
                at: destination, includingPropertiesForKeys: nil
            ).count, 0)
        XCTAssertEqual(try Data(contentsOf: external), Data("private".utf8))
    }

    func testRejectsDirectoryLargerThanLimitWithoutLeavingOutput() throws {
        try Data(repeating: 0x41, count: 32).write(to: source.appendingPathComponent("large.bin"))

        XCTAssertThrowsError(
            try SafeDirectoryImporter.copy(
                from: source, to: destination, maximumSize: 16)
        ) { error in
            XCTAssertEqual(
                error as? SafeDirectoryImporter.ImportError,
                .exceedsMaximumSize)
        }
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(
                at: destination, includingPropertiesForKeys: nil
            ).count, 0)
    }

    func testRejectsRegularFileAsDirectory() throws {
        let file = root.appendingPathComponent("not-a-folder")
        try Data("file".utf8).write(to: file)
        XCTAssertThrowsError(
            try SafeDirectoryImporter.copy(
                from: file, to: destination, maximumSize: 1_024))
    }
}
