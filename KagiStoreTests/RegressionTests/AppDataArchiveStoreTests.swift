//
//  AppDataArchiveStoreTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class AppDataArchiveStoreTests: XCTestCase {
    private struct Manifest: Encodable {
        let schemaVersion: Int
        let bundleIdentifier: String
        let access: AppDataAccess
        let createdAt: Date
        let includedPaths: [String]
    }

    func testArchivePersistsAndRestoresThroughLifecycleStates() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDataArchiveStore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archiveURL = root.appendingPathComponent("reader.zip")
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Documents/notes.txt", data: Data("reader data".utf8))
        let manifest = Manifest(
            schemaVersion: 1,
            bundleIdentifier: "com.example.reader",
            access: .documents,
            createdAt: Date(),
            includedPaths: ["Documents/notes.txt"])
        try writer.addFile(
            path: "KagiStoreAppDataManifest.json",
            data: try JSONEncoder().encode(manifest))
        try writer.write(to: archiveURL)
        let digest = try InstallPipeline.artifactSHA256(at: archiveURL)
        let size = try XCTUnwrap(
            archiveURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)

        let store = AppDataArchiveStore(rootDirectory: root)
        let record = AppDataArchive(
            bundleIdentifier: "com.example.reader",
            appName: "Reader",
            archivePath: archiveURL.path,
            createdAt: Date(),
            bytes: size,
            state: .backingUp,
            access: .documents,
            includedPaths: ["Documents/notes.txt"],
            archiveSHA256: digest)
        XCTAssertTrue(store.record(record))
        XCTAssertTrue(store.setState(.offloaded, for: record.bundleIdentifier))

        let restoredStore = AppDataArchiveStore(rootDirectory: root)
        restoredStore.load()
        XCTAssertEqual(restoredStore.archive(for: record.bundleIdentifier)?.state, .offloaded)
        XCTAssertEqual(
            try restoredStore.verifiedArchiveURL(for: record.bundleIdentifier),
            archiveURL)
        XCTAssertTrue(restoredStore.setState(.reactivating, for: record.bundleIdentifier))
        XCTAssertTrue(restoredStore.setState(.restored, for: record.bundleIdentifier))
        XCTAssertEqual(restoredStore.archive(for: record.bundleIdentifier)?.state, .restored)
    }

    func testInvalidReplacementCannotBypassValidationForExistingBundleIdentifier() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDataArchiveReplacement-\\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archiveURL = root.appendingPathComponent("reader.zip")
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Documents/notes.txt", data: Data("reader data".utf8))
        try writer.write(to: archiveURL)
        let digest = try InstallPipeline.artifactSHA256(at: archiveURL)
        let size = try XCTUnwrap(archiveURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let store = AppDataArchiveStore(rootDirectory: root)
        let valid = AppDataArchive(
            bundleIdentifier: "com.example.reader", appName: "Reader",
            archivePath: archiveURL.path, createdAt: Date(), bytes: size,
            state: .offloaded, access: .documents, includedPaths: ["Documents/notes.txt"],
            archiveSHA256: digest)
        XCTAssertTrue(store.record(valid))

        let invalid = AppDataArchive(
            bundleIdentifier: "com.example.reader", appName: "Reader",
            archivePath: root.appendingPathComponent("../outside.zip").path,
            createdAt: Date(), bytes: size, state: .offloaded, access: .documents,
            includedPaths: ["../outside"], archiveSHA256: "not-a-digest")
        XCTAssertFalse(store.record(invalid))
        XCTAssertEqual(store.archive(for: valid.bundleIdentifier), valid)
    }

    func testChangedArchiveBytesAreRefusedBeforeRestore() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDataArchiveTamper-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archiveURL = root.appendingPathComponent("reader.zip")
        try Data("not a zip".utf8).write(to: archiveURL)
        let record = AppDataArchive(
            bundleIdentifier: "com.example.reader",
            appName: "Reader",
            archivePath: archiveURL.path,
            createdAt: Date(),
            bytes: 9,
            state: .offloaded,
            access: .documents,
            includedPaths: ["Documents/notes.txt"],
            archiveSHA256: String(repeating: "0", count: 64))
        let store = AppDataArchiveStore(rootDirectory: root)
        XCTAssertTrue(store.record(record))
        XCTAssertThrowsError(
            try store.verifiedArchiveURL(for: record.bundleIdentifier))
    }
}
