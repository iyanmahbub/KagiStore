//
//  LibraryImportControllerTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class LibraryImportControllerTests: XCTestCase {
    func testControllerForwardsWorkspaceSizeLimitToChunkedStaging() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryImportController-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("too-large.bin")
        try Data(repeating: 0x4A, count: 32).write(to: source)
        let destination = root.appendingPathComponent("workspace", isDirectory: true)
        let controller = LibraryImportController(
            source: source,
            directory: destination,
            maximumSize: 16)

        do {
            _ = try await controller.run()
            XCTFail("The Files workspace's size limit must apply to chunked imports.")
        } catch let error as SecurityScopedFileCopier.CopyError {
            XCTAssertEqual(error, .exceedsMaximumSize)
        }

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
    }
}
