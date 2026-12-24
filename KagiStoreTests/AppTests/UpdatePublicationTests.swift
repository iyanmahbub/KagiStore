//
//  UpdatePublicationTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class UpdatePublicationTests: XCTestCase {
    func testMismatchedUpdateKeepsPreviousRetainedPackageAndDownloadedArchive() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-publication-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let retained = directory.appendingPathComponent("retained.ipa")
        let downloaded = directory.appendingPathComponent("downloaded.ipa")
        try Data("previous retained package".utf8).write(to: retained)
        try makeIPA(bundleIdentifier: "com.example.unexpected", version: "2.0").write(to: downloaded)
        let previousBytes = try Data(contentsOf: retained)

        let entry = LibraryEntry(
            bundleIdentifier: "com.example.expected", name: "Expected",
            versionString: "1.0", origin: .file, packageURL: retained)
        let libraryFile = directory.appendingPathComponent("library.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([entry]).write(to: libraryFile)
        let library = LibraryStore(inspector: IPAInspector(), fileURL: libraryFile)
        library.load()

        let result = await library.importStagedPackage(
            at: downloaded,
            origin: .file,
            replaceExisting: true,
            expectedBundleIdentifier: "com.example.expected",
            expectedVersion: "2.0")

        XCTAssertNil(result)
        XCTAssertEqual(library.entries.count, 1)
        XCTAssertEqual(library.entries[0].bundleIdentifier, "com.example.expected")
        XCTAssertEqual(library.entries[0].versionString, "1.0")
        XCTAssertEqual(library.entries[0].packageURL, retained)
        XCTAssertEqual(try Data(contentsOf: retained), previousBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloaded.path))
        XCTAssertTrue(library.importError?.contains("does not match") == true)

        let incompleteMetadataPackage = directory.appendingPathComponent("incomplete.ipa")
        let incompletePackageData = try makeIPA(
            bundleIdentifier: "com.example.expected", version: "2.0")
        try incompletePackageData.write(to: incompleteMetadataPackage)
        let incompleteResult = await library.importStagedPackage(
            at: incompleteMetadataPackage,
            origin: .file,
            expectedBundleIdentifier: "com.example.expected")
        XCTAssertNil(incompleteResult)
        XCTAssertTrue(FileManager.default.fileExists(atPath: incompleteMetadataPackage.path))
        XCTAssertEqual(library.entries[0].packageURL, retained)
    }

    func testReviewedReplacementDigestMismatchLeavesCurrentAndCandidateUntouched() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("replacement-digest-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let retained = directory.appendingPathComponent("retained.ipa")
        let candidate = directory.appendingPathComponent("candidate.ipa")
        try makeIPA(bundleIdentifier: "com.example.expected", version: "1.0").write(to: retained)
        try makeIPA(bundleIdentifier: "com.example.expected", version: "2.0").write(to: candidate)
        let oldBytes = try Data(contentsOf: retained)
        let entry = LibraryEntry(bundleIdentifier: "com.example.expected", name: "Expected",
            versionString: "1.0", origin: .file, packageURL: retained)
        let index = directory.appendingPathComponent("library.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([entry]).write(to: index)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: index)
        store.load()

        let outcome = await store.importStagedPackage(
            at: candidate, replaceExisting: true,
            expectedBundleIdentifier: entry.bundleIdentifier, expectedVersion: "2.0",
            expectedPackageSHA256: String(repeating: "0", count: 64),
            expectedExistingSHA256: try InstallPipeline.artifactSHA256(at: retained))

        XCTAssertNil(outcome)
        XCTAssertEqual(try Data(contentsOf: retained), oldBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: candidate.path))
        XCTAssertTrue(store.importError?.contains("candidate bytes changed after review") == true)
        XCTAssertEqual(store.entries.first?.packageURL, retained)
    }

    func testSuccessfulReplacementPreservesPriorArchiveLineageAndProvenance() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("replacement-history-\(UUID().uuidString)", isDirectory: true)
        let imports = directory.appendingPathComponent("Imports", isDirectory: true)
        try FileManager.default.createDirectory(at: imports, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let retained = imports.appendingPathComponent("old.ipa")
        let candidate = directory.appendingPathComponent("candidate.ipa")
        try makeIPA(bundleIdentifier: "com.example.history", version: "1.0").write(to: retained)
        try makeIPA(bundleIdentifier: "com.example.history", version: "2.0").write(to: candidate)
        let oldDigest = try InstallPipeline.artifactSHA256(at: retained)
        let candidateDigest = try InstallPipeline.artifactSHA256(at: candidate)
        let oldProvenance = LibraryEntry.SourceProvenance(
            feedID: URL(string: "https://catalog.example/feed.json")!,
            appRecordID: "com.example.history", version: "1.0", linkID: "release-old")
        var entry = LibraryEntry(
            bundleIdentifier: "com.example.history", name: "History", versionString: "1.0",
            origin: .source(oldProvenance.feedID), packageURL: retained)
        entry.sourceProvenance = oldProvenance
        let index = directory.appendingPathComponent("library.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([entry]).write(to: index)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: index, workspaceDirectory: directory)
        store.load()

        let result = await store.importStagedPackage(
            at: candidate, origin: .file, replaceExisting: true,
            expectedBundleIdentifier: entry.bundleIdentifier, expectedVersion: "2.0",
            expectedPackageSHA256: candidateDigest, expectedExistingSHA256: oldDigest)

        let newURL = try XCTUnwrap(result)
        let updated = try XCTUnwrap(store.entries.first)
        XCTAssertEqual(updated.packageURL, newURL)
        XCTAssertEqual(updated.versionString, "2.0")
        XCTAssertEqual(updated.packageLineage.count, 2)
        XCTAssertEqual(updated.packageLineage[0].sourceProvenance, oldProvenance)
        XCTAssertEqual(updated.packageLineage[0].packageURL, retained)
        XCTAssertEqual(updated.packageLineage[1].parentSHA256, oldDigest)
        XCTAssertEqual(updated.packageLineage[1].packageSHA256, candidateDigest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: retained.path), "The replaced artifact remains available through lineage.")
        XCTAssertEqual(try Data(contentsOf: retained), try makeIPA(bundleIdentifier: "com.example.history", version: "1.0"))
    }

    func testReplacementIndexSaveFailureRestoresStagedCandidateAndOldLibraryState() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("replacement-rollback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let retained = directory.appendingPathComponent("retained.ipa")
        let candidate = directory.appendingPathComponent("candidate.ipa")
        try makeIPA(bundleIdentifier: "com.example.rollback", version: "1.0").write(to: retained)
        try makeIPA(bundleIdentifier: "com.example.rollback", version: "2.0").write(to: candidate)
        let oldBytes = try Data(contentsOf: retained)
        let entry = LibraryEntry(bundleIdentifier: "com.example.rollback", name: "Rollback",
            versionString: "1.0", origin: .file, packageURL: retained)
        let index = directory.appendingPathComponent("library.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([entry]).write(to: index)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: index)
        store.load()
        try FileManager.default.removeItem(at: index)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: true)

        let result = await store.importStagedPackage(
            at: candidate, replaceExisting: true,
            expectedBundleIdentifier: entry.bundleIdentifier, expectedVersion: "2.0")

        XCTAssertNil(result)
        XCTAssertEqual(store.entries.first?.packageURL, retained)
        XCTAssertEqual(store.entries.first?.versionString, "1.0")
        XCTAssertEqual(try Data(contentsOf: retained), oldBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: candidate.path), "Candidate is restored for safe retry.")
        XCTAssertNotNil(store.persistenceError)
    }

    private func makeIPA(bundleIdentifier: String, version: String) throws -> Data {
        var writer = ZipArchiveWriter()
        let plist = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": bundleIdentifier,
                "CFBundleShortVersionString": version,
                "CFBundleVersion": "1",
                "CFBundleExecutable": "Demo",
                "CFBundleName": "Demo",
            ], format: .xml, options: 0)
        try writer.addFile(path: "Payload/Demo.app/Info.plist", data: plist)
        try writer.addFile(path: "Payload/Demo.app/Demo", data: Data("binary".utf8))
        return try writer.serialized()
    }
}
