//
//  WorkspaceFileOperationsTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class WorkspaceFileOperationsTests: XCTestCase {
    func testCreateAndRenameWorkspaceFoldersWithoutReplacingContents() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let created = try WorkspaceFileOperations.createFolder(
            named: "Incoming", in: parent, root: parent)
        let marker = created.appendingPathComponent("keep.txt")
        try Data("preserved".utf8).write(to: marker)
        let renamed = try WorkspaceFileOperations.rename(
            itemAt: created, to: "Ready", root: parent)

        XCTAssertEqual(renamed.lastPathComponent, "Ready")
        XCTAssertEqual(try Data(contentsOf: renamed.appendingPathComponent("keep.txt")), Data("preserved".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: created.path))
    }

    func testRejectsTraversalNamesSymlinksAndNameCollisions() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let secret = outside.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: secret)

        XCTAssertThrowsError(
            try WorkspaceFileOperations.createFolder(named: "../escape", in: workspace, root: workspace)
        ) {
            XCTAssertEqual($0 as? WorkspaceFileOperations.OperationError, .invalidName)
        }
        let existing = try WorkspaceFileOperations.createFolder(
            named: "Existing", in: workspace, root: workspace)
        XCTAssertThrowsError(
            try WorkspaceFileOperations.createFolder(named: "Existing", in: workspace, root: workspace)
        ) {
            XCTAssertEqual($0 as? WorkspaceFileOperations.OperationError, .destinationExists)
        }
        let link = workspace.appendingPathComponent("linked-secret.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        XCTAssertThrowsError(
            try WorkspaceFileOperations.rename(itemAt: link, to: "renamed.txt", root: workspace)
        ) {
            XCTAssertEqual($0 as? WorkspaceFileOperations.OperationError, .symbolicLink)
        }
        _ = try WorkspaceFileOperations.createFolder(named: "Other", in: workspace, root: workspace)
        XCTAssertThrowsError(
            try WorkspaceFileOperations.rename(itemAt: existing, to: "Other", root: workspace)
        ) {
            XCTAssertEqual($0 as? WorkspaceFileOperations.OperationError, .destinationExists)
        }
        XCTAssertEqual(try Data(contentsOf: secret), Data("secret".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("escape").path))
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceFileOperations-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
