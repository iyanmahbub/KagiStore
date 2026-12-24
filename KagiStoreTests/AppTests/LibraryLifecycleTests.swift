//
//  LibraryLifecycleTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
import KagiStoreKit
@testable import KagiStore

final class LibraryLifecycleTests: XCTestCase {
    func testImportedPackageVersionDoesNotReplaceInstalledVersion() throws {
        var entry = LibraryEntry(
            bundleIdentifier: "org.example.app",
            name: "Example",
            versionString: "3.0",
            origin: .file,
            packageURL: URL(fileURLWithPath: "/tmp/Example.ipa"),
            status: .installed,
            installedVersionString: "2.0",
            isFavorite: true,
            isPinned: true)

        entry.updateAvailableVersion = "2.5"
        let data = try JSONEncoder().encode(entry)
        let restored = try JSONDecoder().decode(LibraryEntry.self, from: data)

        XCTAssertEqual(restored.versionString, "3.0")
        XCTAssertEqual(restored.installedVersionString, "2.0")
        XCTAssertTrue(restored.isFavorite)
        XCTAssertTrue(restored.isPinned)
        XCTAssertFalse(restored.hasUpdate, "The retained 3.0 IPA already exceeds the 2.5 feed version.")
    }

    func testSourceFeedOriginSurvivesLibraryEntryPersistenceAndCanBeUpdated() throws {
        let sourceURL = try XCTUnwrap(URL(string: "https://catalog.example/feed.json"))
        var entry = LibraryEntry(
            bundleIdentifier: "org.example.storefront",
            name: "Storefront App",
            versionString: "4.2",
            origin: .source(sourceURL),
            packageURL: URL(fileURLWithPath: "/tmp/Storefront.ipa"))

        let data = try JSONEncoder().encode(entry)
        let restored = try JSONDecoder().decode(LibraryEntry.self, from: data)
        XCTAssertEqual(restored.origin, .source(sourceURL))

        entry.origin = .file
        XCTAssertEqual(entry.origin, .file)
    }

    func testStableSourceProvenancePersistsWithoutRetainingSignedDownloadURL() throws {
        let feed = try XCTUnwrap(URL(string: "https://catalog.example/apps.json"))
        let provenance = LibraryEntry.SourceProvenance(
            feedID: feed, appRecordID: "org.example.storefront",
            version: "4.2", linkID: "sha256:abc123")
        var entry = LibraryEntry(
            bundleIdentifier: "org.example.storefront", name: "Storefront App",
            versionString: "4.2", origin: .source(feed),
            packageURL: URL(fileURLWithPath: "/tmp/Storefront.ipa"))
        entry.sourceProvenance = provenance

        let restored = try JSONDecoder().decode(
            LibraryEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(restored.sourceProvenance?.feedID, feed)
        XCTAssertEqual(restored.sourceProvenance?.appRecordID, "org.example.storefront")
        XCTAssertEqual(restored.sourceProvenance?.version, "4.2")
        XCTAssertEqual(restored.sourceProvenance?.linkID, "sha256:abc123")
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(restored)) as? [String: Any])
        let savedProvenance = try XCTUnwrap(object["sourceProvenance"] as? [String: Any])
        XCTAssertNil(savedProvenance["downloadURL"], "Transient signed links are not provenance.")
    }

    func testLegacyInstalledEntryMigratesItsVersionAsInstalledVersion() throws {
        let entry = LibraryEntry(
            bundleIdentifier: "org.example.legacy",
            name: "Legacy",
            versionString: "1.4",
            origin: .file,
            status: .installed)
        var legacy = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        legacy.removeValue(forKey: "installedVersionString")
        legacy.removeValue(forKey: "isFavorite")
        legacy.removeValue(forKey: "isPinned")
        let restored = try JSONDecoder().decode(
            LibraryEntry.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(restored.installedVersionString, "1.4")
        XCTAssertFalse(restored.isFavorite)
        XCTAssertFalse(restored.isPinned)
    }
}

@MainActor
extension LibraryLifecycleTests {
    func testBatchRemovalPersistsOnceAndPreservesPackageArtifacts() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-batch-remove-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let indexURL = root.appendingPathComponent("library.json")
        let artifact = root.appendingPathComponent("Retained.ipa")
        try Data("retained archive".utf8).write(to: artifact)
        let entries = [
            LibraryEntry(bundleIdentifier: "org.example.one", name: "One", versionString: "1", origin: .file, packageURL: artifact),
            LibraryEntry(bundleIdentifier: "org.example.two", name: "Two", versionString: "1", origin: .file),
        ]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(entries).write(to: indexURL)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: indexURL)
        store.load()

        let results = store.removeBatch(bundleIdentifiers: ["org.example.one", "org.example.two", "org.example.missing"])

        XCTAssertEqual(results.filter { $0.status == .succeeded }.count, 2)
        XCTAssertEqual(results.filter { $0.status == .skipped }.count, 1)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.path), "Batch removal keeps package bytes for recovery.")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertTrue(try decoder.decode([LibraryEntry].self, from: Data(contentsOf: indexURL)).isEmpty)
    }

    func testBatchRemovalRollsBackAllInMemoryRecordsWhenIndexSaveFails() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-batch-rollback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let indexURL = root.appendingPathComponent("library.json")
        let entry = LibraryEntry(
            bundleIdentifier: "org.example.rollback", name: "Rollback", versionString: "1", origin: .file)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([entry]).write(to: indexURL)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: indexURL)
        store.load()
        try FileManager.default.removeItem(at: indexURL)
        try FileManager.default.createDirectory(at: indexURL, withIntermediateDirectories: true)

        let results = store.removeBatch(bundleIdentifiers: [entry.bundleIdentifier])

        XCTAssertEqual(results.first?.status, .failed)
        XCTAssertEqual(store.entries, [entry], "A failed atomic index write must not drop records from the live store.")
    }

    func testPackageLineageRoundTripsAndLegacyEntriesDefaultToEmptyHistory() throws {
        let feed = try XCTUnwrap(URL(string: "https://catalog.example/feed.json"))
        let provenance = LibraryEntry.SourceProvenance(
            feedID: feed, appRecordID: "org.example.app", version: "2.0", linkID: "stable-release")
        let lineage = try XCTUnwrap(LibraryEntry.PackageLineage(
            operation: .replaced, packageSHA256: String(repeating: "A", count: 64),
            parentSHA256: String(repeating: "b", count: 64),
            packageURL: URL(fileURLWithPath: "/tmp/replacement.ipa"),
            sourceProvenance: provenance))
        let entry = LibraryEntry(
            bundleIdentifier: "org.example.app", name: "Example", versionString: "2.0",
            origin: .source(feed), packageURL: lineage.packageURL,
            packageLineage: [lineage])
        let encoded = try JSONEncoder().encode(entry)
        let restored = try JSONDecoder().decode(LibraryEntry.self, from: encoded)
        XCTAssertEqual(restored.packageLineage, [lineage])
        XCTAssertEqual(restored.packageLineage.first?.packageSHA256, String(repeating: "a", count: 64))
        XCTAssertNil(LibraryEntry.PackageLineage(
            operation: .imported, packageSHA256: "not-a-digest"))

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "packageLineage")
        let migrated = try JSONDecoder().decode(
            LibraryEntry.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(migrated.packageLineage, [])
    }
}
