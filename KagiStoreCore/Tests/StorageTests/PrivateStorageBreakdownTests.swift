// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class PrivateStorageBreakdownTests: XCTestCase {
    func testMeasuresDocumentsCachesTemporaryAndRetainedBundles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PrivateStorage-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("Documents")
        let library = root.appendingPathComponent("Library")
        let temporary = root.appendingPathComponent("tmp")
        let source = documents.appendingPathComponent("source.app", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Caches"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 13).write(to: documents.appendingPathComponent("package.ipa"))
        try Data(repeating: 2, count: 7).write(to: library.appendingPathComponent("Caches/item"))
        try Data(repeating: 3, count: 5).write(to: temporary.appendingPathComponent(".staging"))
        try Data(repeating: 4, count: 3).write(to: source.appendingPathComponent("binary"))

        let report = PrivateStorageBreakdown.measure(
            documentsDirectory: documents,
            libraryDirectory: library,
            temporaryDirectory: temporary,
            retainedSourceBundles: [source]
        )
        XCTAssertEqual(report.documents.byteCount, 13)
        XCTAssertEqual(report.libraryDatabasesAndCaches.byteCount, 7)
        XCTAssertEqual(report.temporaryStaging.byteCount, 5)
        XCTAssertEqual(report.retainedResignSources.byteCount, 3)
        XCTAssertEqual(report.totalBytes, 28)
    }
}
