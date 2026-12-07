// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import CoreInfrastructure

final class BoundedFileReaderTests: XCTestCase {
    func testReadsARegularFileUpToTheExactLimit() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-BoundedRead-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("1234".utf8).write(to: url)

        XCTAssertEqual(try BoundedFileReader.read(from: url, maximumSize: 4), Data("1234".utf8))
    }

    func testRejectsAnOversizedFileBeforeReturningItsContents() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-BoundedRead-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("12345".utf8).write(to: url)

        XCTAssertThrowsError(try BoundedFileReader.read(from: url, maximumSize: 4)) { error in
            XCTAssertEqual(error as? BoundedFileReader.ReadError, .exceedsMaximumSize)
        }
    }

    func testRejectsEmptyFilesAndDirectories() throws {
        let emptyFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-BoundedRead-\(UUID().uuidString)")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-BoundedRead-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: emptyFile)
            try? FileManager.default.removeItem(at: directory)
        }
        try Data().write(to: emptyFile)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        XCTAssertThrowsError(try BoundedFileReader.read(from: emptyFile, maximumSize: 4)) { error in
            XCTAssertEqual(error as? BoundedFileReader.ReadError, .emptyFile)
        }
        XCTAssertThrowsError(try BoundedFileReader.read(from: directory, maximumSize: 4)) { error in
            XCTAssertEqual(error as? BoundedFileReader.ReadError, .notRegularFile)
        }
    }
}
