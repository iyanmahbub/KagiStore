//
//  LibraryLifecycleTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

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
