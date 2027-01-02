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

    func testPreferredUpdateSourcePersistsOnlyStableFeedIdentity() throws {
        let privateFeedURL = URL(
            string:
                "https://user:secret@CATALOG.example/apps.json?token=temporary#section")!
        let entry = LibraryEntry(
            bundleIdentifier: "org.example.preferred", name: "Preferred App",
            versionString: "1.0", origin: .file,
            preferredUpdateSourceURL: privateFeedURL)

        let stableURL = try XCTUnwrap(URL(string: "https://catalog.example/apps.json"))
        XCTAssertEqual(entry.preferredUpdateSourceURL, stableURL)
        let restored = try JSONDecoder().decode(
            LibraryEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(restored.preferredUpdateSourceURL, stableURL)

        let invalidEntry = LibraryEntry(
            bundleIdentifier: "org.example.invalid", name: "Invalid",
            versionString: "1.0", origin: .file,
            preferredUpdateSourceURL: URL(string: "file:///tmp/not-a-feed"))
        XCTAssertNil(invalidEntry.preferredUpdateSourceURL)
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

    func testOffloadedStatePersistsAndLegacyEntriesDefaultToNotOffloaded() throws {
        let offloaded = LibraryEntry(
            bundleIdentifier: "org.example.offloaded", name: "Offloaded",
            versionString: "2.0", origin: .file, isOffloaded: true)
        let restored = try JSONDecoder().decode(
            LibraryEntry.self, from: JSONEncoder().encode(offloaded))
        XCTAssertTrue(restored.isOffloaded)
        XCTAssertNil(restored.packageURL)

        var legacy = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(offloaded)) as? [String: Any])
        legacy.removeValue(forKey: "isOffloaded")
        let migrated = try JSONDecoder().decode(
            LibraryEntry.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertFalse(migrated.isOffloaded)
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
        XCTAssertNil(restored.preferredUpdateSourceURL)
    }
}

@MainActor
extension LibraryLifecycleTests {
    func testOffloadedLibraryFilterShowsOnlyIntentionallyOffloadedEntries() async {
        let offloaded = LibraryEntry(
            bundleIdentifier: "org.example.offloaded-filter", name: "Offloaded",
            versionString: "1.0", origin: .file, isOffloaded: true)
        let retained = LibraryEntry(
            bundleIdentifier: "org.example.retained-filter", name: "Retained",
            versionString: "1.0", origin: .file,
            packageURL: URL(fileURLWithPath: "/tmp/retained.ipa"))
        let results = await LibraryListQueryService.shared.sortedEntries(
            [offloaded, retained], revision: 9_991,
            sort: .name, filter: .offloaded)
        XCTAssertEqual(results.map(\.bundleIdentifier), [offloaded.bundleIdentifier])
    }

    func testOffloadRemovesManagedIPAButPreservesInstalledLibraryState() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-offload-\(UUID().uuidString)", isDirectory: true)
        let imports = root.appendingPathComponent("Imports", isDirectory: true)
        try FileManager.default.createDirectory(at: imports, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let archive = imports.appendingPathComponent("Example.ipa")
        try Data("verified test package bytes".utf8).write(to: archive)
        let entry = LibraryEntry(
            bundleIdentifier: "org.example.offload", name: "Example",
            versionString: "1.0", origin: .source(URL(string: "https://catalog.example/feed.json")!),
            packageURL: archive, status: .installed, installedVersionString: "1.0")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let indexURL = root.appendingPathComponent("library.json")
        try encoder.encode([entry]).write(to: indexURL)

        let store = LibraryStore(
            inspector: IPAInspector(), fileURL: indexURL, workspaceDirectory: root)
        let history = LibraryManagementStore(
            workspaceDirectory: root, historyURL: root.appendingPathComponent("operations.json"))
        store.configureOperationHistory(history)
        store.load()

        XCTAssertTrue(store.offloadPackage(bundleIdentifier: entry.bundleIdentifier))
        let offloaded = try XCTUnwrap(store.entries.first)
        XCTAssertTrue(offloaded.isOffloaded)
        XCTAssertNil(offloaded.packageURL)
        XCTAssertEqual(offloaded.status, .installed)
        XCTAssertEqual(offloaded.installedVersionString, "1.0")
        XCTAssertTrue(offloaded.origin == entry.origin)
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
        XCTAssertEqual(history.records.last?.outcome, .succeeded)
        await history.refresh(entries: store.entries)
        let lifecycle = try XCTUnwrap(history.snapshot?.lifecycle.first)
        XCTAssertTrue(lifecycle.flags.contains(.offloaded))
        XCTAssertTrue(lifecycle.validationSummary?.contains("intentionally offloaded") == true)

        let reopened = LibraryStore(
            inspector: IPAInspector(), fileURL: indexURL, workspaceDirectory: root)
        reopened.load()
        XCTAssertTrue(reopened.entries.first?.isOffloaded == true)
    }

    func testActivePackageUsePreventsOffloadUntilDeliveryReleasesLease() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-offload-lease-\(UUID().uuidString)", isDirectory: true)
        let imports = root.appendingPathComponent("Imports", isDirectory: true)
        try FileManager.default.createDirectory(at: imports, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = imports.appendingPathComponent("Leased.ipa")
        try Data("leased package bytes".utf8).write(to: archive)
        let entry = LibraryEntry(
            bundleIdentifier: "org.example.leased", name: "Leased",
            versionString: "1.0", origin: .file, packageURL: archive)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let indexURL = root.appendingPathComponent("library.json")
        try encoder.encode([entry]).write(to: indexURL)
        let store = LibraryStore(
            inspector: IPAInspector(), fileURL: indexURL, workspaceDirectory: root)
        store.load()

        XCTAssertTrue(store.beginPackageUse(bundleIdentifier: entry.bundleIdentifier))
        XCTAssertFalse(store.offloadPackage(bundleIdentifier: entry.bundleIdentifier))
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
        store.endPackageUse(bundleIdentifier: entry.bundleIdentifier)
        XCTAssertTrue(store.offloadPackage(bundleIdentifier: entry.bundleIdentifier))
    }

    func testOffloadRefusesPackageSharedByAnotherLibraryEntry() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-offload-shared-\(UUID().uuidString)", isDirectory: true)
        let imports = root.appendingPathComponent("Imports", isDirectory: true)
        try FileManager.default.createDirectory(at: imports, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = imports.appendingPathComponent("Shared.ipa")
        try Data("shared test package bytes".utf8).write(to: archive)
        let first = LibraryEntry(
            bundleIdentifier: "org.example.first", name: "First",
            versionString: "1.0", origin: .file, packageURL: archive)
        let second = LibraryEntry(
            bundleIdentifier: "org.example.second", name: "Second",
            versionString: "1.0", origin: .file, packageURL: archive)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let indexURL = root.appendingPathComponent("library.json")
        try encoder.encode([first, second]).write(to: indexURL)
        let store = LibraryStore(
            inspector: IPAInspector(), fileURL: indexURL, workspaceDirectory: root)
        store.load()

        XCTAssertFalse(store.offloadPackage(bundleIdentifier: first.bundleIdentifier))
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
        XCTAssertFalse(store.entries.first?.isOffloaded ?? true)
    }

    func testLibraryIndexRejectsDuplicateBundleIdentifiersWithoutReplacingCurrentState() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-duplicate-index-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let indexURL = root.appendingPathComponent("library.json")
        let existing = LibraryEntry(
            bundleIdentifier: "org.example.existing", name: "Existing",
            versionString: "1.0", origin: .file)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([existing]).write(to: indexURL)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: indexURL)
        store.load()
        XCTAssertEqual(store.entries, [existing])

        let ambiguous = [
            LibraryEntry(
                bundleIdentifier: "org.example.duplicate", name: "First",
                versionString: "1.0", origin: .file),
            LibraryEntry(
                bundleIdentifier: "org.example.duplicate", name: "Second",
                versionString: "2.0", origin: .file),
        ]
        try encoder.encode(ambiguous).write(to: indexURL)
        store.load()

        XCTAssertEqual(store.entries, [existing], "A rejected index must not partially replace the active Library.")
        XCTAssertNotNil(store.persistenceError)
        XCTAssertEqual(
            try Data(contentsOf: indexURL), encoder.encode(ambiguous),
            "The ambiguous original index must remain untouched.")
    }

    func testLibraryIndexRejectsOversizedAndSymbolicLinkFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-bounded-index-\\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let indexURL = root.appendingPathComponent("library.json")
        try Data(repeating: 0x20, count: 16 * 1_024 * 1_024 + 1).write(to: indexURL)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: indexURL)
        store.load()
        XCTAssertNotNil(store.persistenceError)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: indexURL.path)[.size] as? Int,
            16 * 1_024 * 1_024 + 1)

        let target = root.appendingPathComponent("target.json")
        try Data("[]".utf8).write(to: target)
        try FileManager.default.removeItem(at: indexURL)
        try FileManager.default.createSymbolicLink(at: indexURL, withDestinationURL: target)
        let linked = LibraryStore(inspector: IPAInspector(), fileURL: indexURL)
        linked.load()
        XCTAssertNotNil(linked.persistenceError)
        XCTAssertEqual(try Data(contentsOf: target), Data("[]".utf8))
    }

    func testLibraryStoreCanSetAndClearPreferredUpdateSource() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-update-source-pin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let indexURL = root.appendingPathComponent("library.json")
        let entry = LibraryEntry(
            bundleIdentifier: "org.example.pin", name: "Pinned", versionString: "1.0", origin: .file)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([entry]).write(to: indexURL)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: indexURL)
        store.load()

        store.setPreferredUpdateSource(
            bundleIdentifier: entry.bundleIdentifier,
            sourceURL: URL(string: "https://feed.example/apps.json?token=secret#fragment"))
        XCTAssertEqual(
            store.entries.first?.preferredUpdateSourceURL,
            URL(string: "https://feed.example/apps.json"))

        store.setPreferredUpdateSource(bundleIdentifier: entry.bundleIdentifier, sourceURL: nil)
        XCTAssertNil(store.entries.first?.preferredUpdateSourceURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let persisted = try decoder.decode([LibraryEntry].self, from: Data(contentsOf: indexURL))
        XCTAssertNil(persisted.first?.preferredUpdateSourceURL)
    }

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
        let lineage = try XCTUnwrap(
            LibraryEntry.PackageLineage(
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
        XCTAssertNil(
            LibraryEntry.PackageLineage(
                operation: .imported, packageSHA256: "not-a-digest"))

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "packageLineage")
        let migrated = try JSONDecoder().decode(
            LibraryEntry.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(migrated.packageLineage, [])
    }
}

@MainActor
extension LibraryLifecycleTests {
    func testManagementInventoryUsesPersistedDigestEvidenceAndDetectsRepackedBytes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-management-inventory-\(UUID().uuidString)", isDirectory: true)
        let imports = root.appendingPathComponent("Imports", isDirectory: true)
        let nestedImports = imports.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedImports, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = nestedImports.appendingPathComponent("Example.ipa")
        try Data("original package bytes".utf8).write(to: archive)
        let originalDigest = try InstallPipeline.artifactSHA256(at: archive).lowercased()
        let lineage = try XCTUnwrap(
            LibraryEntry.PackageLineage(
                operation: .imported, packageSHA256: originalDigest, packageURL: archive))
        let entry = LibraryEntry(
            bundleIdentifier: "org.example.management", name: "Example", versionString: "1.0",
            origin: .file, packageURL: archive, packageLineage: [lineage])
        let manager = LibraryManagementStore(workspaceDirectory: root)
        manager.load()
        manager.record(
            .validatePackage, outcome: .succeeded,
            packageIdentifier: entry.bundleIdentifier, packageSHA256: originalDigest,
            sourceName: archive.lastPathComponent, detail: "Validation completed.")
        await manager.refresh(entries: [entry])
        XCTAssertTrue(manager.snapshot?.lifecycle.first?.flags.contains(.validated) == true)
        XCTAssertFalse(manager.snapshot?.lifecycle.first?.flags.contains(.modifiedOrRepacked) == true)

        try Data("repacked package bytes".utf8).write(to: archive, options: .atomic)
        await manager.refresh(entries: [entry])
        let changedItem = try XCTUnwrap(manager.snapshot?.lifecycle.first)
        XCTAssertTrue(changedItem.flags.contains(.modifiedOrRepacked))
        XCTAssertFalse(changedItem.flags.contains(.validated), "Old validation evidence must not validate changed bytes.")
    }

    func testHistoryReferencedArchiveIsProtectedAndOrphanDeletionIsVerified() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-management-cleanup-\(UUID().uuidString)", isDirectory: true)
        let imports = root.appendingPathComponent("Imports", isDirectory: true)
        try FileManager.default.createDirectory(at: imports, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let protectedArchive = imports.appendingPathComponent("Removed.ipa")
        let orphanArchive = imports.appendingPathComponent("Orphan.ipa")
        try Data("historical package".utf8).write(to: protectedArchive)
        try Data("unreferenced package".utf8).write(to: orphanArchive)
        let protectedDigest = try InstallPipeline.artifactSHA256(at: protectedArchive).lowercased()
        let orphanDigest = try InstallPipeline.artifactSHA256(at: orphanArchive).lowercased()
        let manager = LibraryManagementStore(workspaceDirectory: root)
        manager.load()
        manager.record(
            .removePackage, outcome: .succeeded,
            packageIdentifier: "org.example.removed", packageSHA256: protectedDigest,
            sourceName: protectedArchive.lastPathComponent, packagePaths: [protectedArchive.path],
            detail: "Removed from the index; archive retained for recovery.")
        await manager.refresh(entries: [])
        XCTAssertEqual(manager.snapshot?.files.first(where: { $0.url == protectedArchive })?.role, .archived)
        XCTAssertFalse(
            manager.deleteOrphanedArchive(
                fileID: protectedArchive.standardizedFileURL.path, entries: []))
        XCTAssertTrue(FileManager.default.fileExists(atPath: protectedArchive.path))

        XCTAssertEqual(manager.snapshot?.files.first(where: { $0.url == orphanArchive })?.packageSHA256, orphanDigest)
        XCTAssertTrue(
            manager.deleteOrphanedArchive(
                fileID: orphanArchive.standardizedFileURL.path, entries: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanArchive.path))
        XCTAssertEqual(manager.records.last?.outcome, .succeeded)
    }

    func testInterruptedOperationCanBeRetriedAndMalformedHistoryIsNeverOverwritten() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-management-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let historyURL = root.appendingPathComponent("history.json")
        let manager = LibraryManagementStore(workspaceDirectory: root, historyURL: historyURL)
        manager.load()
        let operationID = UUID()
        manager.record(
            .replacePackage, outcome: .interrupted, packageIdentifier: "org.example.retry",
            detail: "Replacement started; inspect the Library before retrying.", retryEligible: true, id: operationID)
        manager.record(
            .replacePackage, outcome: .failed, packageIdentifier: "org.example.retry",
            detail: "The candidate was unavailable; the retained package was preserved.", retryEligible: true, id: operationID)
        XCTAssertEqual(manager.records.count, 1)
        XCTAssertEqual(manager.records.first?.outcome, .failed)
        let restored = LibraryManagementStore(workspaceDirectory: root, historyURL: historyURL)
        restored.load()
        XCTAssertEqual(restored.records, manager.records)

        let corruptURL = root.appendingPathComponent("corrupt.json")
        try Data("not valid history".utf8).write(to: corruptURL)
        let corrupt = LibraryManagementStore(workspaceDirectory: root, historyURL: corruptURL)
        corrupt.load()
        corrupt.record(.cleanup, outcome: .succeeded, detail: "A new record must not overwrite corrupt history.")
        XCTAssertNotNil(corrupt.persistenceError)
        XCTAssertEqual(try Data(contentsOf: corruptURL), Data("not valid history".utf8))
        XCTAssertTrue(corrupt.records.isEmpty)
    }
}

@MainActor
extension LibraryLifecycleTests {
    func testMissingRetainedPackageAndUnwritableRemovalJournalStayNonDestructive() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-management-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let indexURL = root.appendingPathComponent("library.json")
        let missingArchive = root.appendingPathComponent("Imports/Missing.ipa")
        let entry = LibraryEntry(
            bundleIdentifier: "org.example.missing", name: "Missing", versionString: "1.0",
            origin: .file, packageURL: missingArchive)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([entry]).write(to: indexURL)
        let historyURL = root.appendingPathComponent("history.json")
        try Data("corrupt but preserved".utf8).write(to: historyURL)
        let manager = LibraryManagementStore(workspaceDirectory: root, historyURL: historyURL)
        manager.load()
        let store = LibraryStore(inspector: IPAInspector(), fileURL: indexURL, workspaceDirectory: root)
        store.configureOperationHistory(manager)
        store.load()

        let validation = await store.validateRetainedPackage(bundleIdentifier: entry.bundleIdentifier)
        XCTAssertNil(validation)
        XCTAssertTrue(manager.records.isEmpty, "Invalid persisted history stays untouched when writes are unavailable.")
        XCTAssertNotNil(manager.persistenceError)
        store.remove(bundleIdentifier: entry.bundleIdentifier)

        XCTAssertEqual(store.entries, [entry], "A removal without durable intent history must not change the index.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: indexURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingArchive.path))
        XCTAssertEqual(try Data(contentsOf: historyURL), Data("corrupt but preserved".utf8))
    }
}
