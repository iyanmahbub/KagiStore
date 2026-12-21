//
//  TemporaryArtifactCleanerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class TemporaryArtifactCleanerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cleanup-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testOnlyOldOwnedArtifactsAreRemoved() throws {
        let old = root.appendingPathComponent("KagiZip-old")
        let recent = root.appendingPathComponent("KagiZip-recent")
        let userFile = root.appendingPathComponent("my-export.ipa")
        try Data(repeating: 1, count: 12).write(to: old)
        try Data("recent".utf8).write(to: recent)
        try Data("user".utf8).write(to: userFile)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1)],
            ofItemAtPath: old.path)

        let report = try TemporaryArtifactCleaner.removeStaleArtifacts(
            in: root, olderThan: 60,
            now: Date(timeIntervalSince1970: 10_000))

        XCTAssertEqual(report.removedCount, 1)
        XCTAssertEqual(report.removedBytes, 12)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: userFile.path))
    }

    func testActivePathAndSymlinksAreNeverRemoved() throws {
        let active = root.appendingPathComponent(
            "KagiStore-standard-active",
            isDirectory: true)
        try FileManager.default.createDirectory(
            at: active,
            withIntermediateDirectories: true)
        let activeFile = active.appendingPathComponent("working")
        try Data("active".utf8).write(to: activeFile)
        let link = root.appendingPathComponent("KagiStore-native-link")
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: active)
        for url in [active, link] {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1)],
                ofItemAtPath: url.path)
        }

        let report = try TemporaryArtifactCleaner.removeStaleArtifacts(
            in: root, olderThan: 60,
            now: Date(timeIntervalSince1970: 10_000),
            preserving: [activeFile])

        XCTAssertEqual(report.removedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path))
    }

    func testRejectsWorkspaceOutsideTemporaryRootAndNegativeAge() {
        let workspaceOutsideTemporaryRoot =
            root
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        XCTAssertThrowsError(
            try TemporaryArtifactCleaner.removeStaleArtifacts(
                in: workspaceOutsideTemporaryRoot, olderThan: 60))
        XCTAssertThrowsError(
            try TemporaryArtifactCleaner.removeStaleArtifacts(
                in: root, olderThan: -1))
    }
}
