//
//  AtomicFileWriterTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Atomic writes create, overwrite, and leave no staging files.
final class AtomicFileWriterTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "atomic-\(UUID().uuidString)",
                isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testCreatesFileAndParents() throws {
        let target = directory.appendingPathComponent("nested/file.bin")
        try AtomicFileWriter().write(Data("one".utf8), to: target)
        XCTAssertEqual(
            try Data(contentsOf: target),
            Data("one".utf8))
    }

    func testOverwritesInPlace() throws {
        let target = directory.appendingPathComponent("file.bin")
        let writer = AtomicFileWriter()
        try writer.write(Data("one".utf8), to: target)
        try writer.write(Data("two!".utf8), to: target)
        XCTAssertEqual(
            try Data(contentsOf: target),
            Data("two!".utf8))
    }

    func testNoStagingFilesRemain() throws {
        let target = directory.appendingPathComponent("file.bin")
        try AtomicFileWriter().write(Data("x".utf8), to: target)
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: directory.path)
        XCTAssertEqual(leftovers, ["file.bin"])
    }
}
