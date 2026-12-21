//
//  SourcePersistenceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class SourcePersistenceTests: XCTestCase {
    func testCorruptSourceFileIsPreservedAndDoesNotPreventLaunchState() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "source-restore-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sources.json")
        let corrupt = Data("{ invalid source data".utf8)
        try corrupt.write(to: file)

        let store = SourceStore(client: SourceClient(), fileURL: file)
        store.load()

        XCTAssertTrue(store.records.isEmpty)
        XCTAssertNotNil(store.persistenceError)
        XCTAssertEqual(
            try Data(contentsOf: file), corrupt,
            "corrupt source data must not be silently overwritten")
    }

    func testMissingSourceFileInitializesDefaults() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "source-fresh-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sources.json")

        let store = SourceStore(client: SourceClient(), fileURL: file)
        store.load()

        XCTAssertTrue(store.records.isEmpty)
        XCTAssertNil(store.persistenceError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(
            try JSONDecoder().decode(
                [SourceRecord].self,
                from: Data(contentsOf: file)), [])
    }
}
