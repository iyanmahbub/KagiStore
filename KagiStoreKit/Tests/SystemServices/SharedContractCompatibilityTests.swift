//
//  SharedContractCompatibilityTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class SharedContractCompatibilityTests: XCTestCase {
    func testRemoteSourceRecordSchemaPreservesRenamedDisplayName() throws {
        // The remote revision persisted displayName but had no
        // hasCustomDisplayName field. This fixture represents a renamed row.
        let legacy = Data("""
            {"feedURL":"https://feeds.example/apps.json","displayName":"My Apps"}
            """.utf8)

        let record = try JSONDecoder().decode(SourceRecord.self, from: legacy)

        XCTAssertEqual(record.displayName, "My Apps")
        XCTAssertTrue(record.hasCustomDisplayName)

        let roundTripped = try JSONDecoder().decode(
            SourceRecord.self, from: JSONEncoder().encode(record))
        XCTAssertTrue(roundTripped.hasCustomDisplayName)
    }

    func testRemoteLibraryEntrySchemaMigratesInstalledVersionAndDefaultsOrganization() throws {
        let entry = LibraryEntry(
            bundleIdentifier: "org.example.app",
            name: "Example",
            versionString: "2.4",
            origin: .file,
            status: .installed)
        var remoteShape = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])

        // These values were not represented in the remote model schema.
        remoteShape.removeValue(forKey: "installedVersionString")
        remoteShape.removeValue(forKey: "isFavorite")
        remoteShape.removeValue(forKey: "isPinned")
        remoteShape.removeValue(forKey: "sourceProvenance")
        let data = try JSONSerialization.data(withJSONObject: remoteShape)

        let restored = try JSONDecoder().decode(LibraryEntry.self, from: data)

        XCTAssertEqual(restored.bundleIdentifier, "org.example.app")
        XCTAssertEqual(restored.installedVersionString, "2.4")
        XCTAssertFalse(restored.isFavorite)
        XCTAssertFalse(restored.isPinned)
        XCTAssertNil(restored.sourceProvenance)
    }

    func testRemoteStoreAppSchemaWithoutScreenshotsDecodesWithEmptyScreenshots() throws {
        let json = Data("""
            {"bundleIdentifier":"org.example.app","name":"Example","category":"utilities","versions":[]}
            """.utf8)

        let app = try JSONDecoder().decode(StoreApp.self, from: json)

        XCTAssertEqual(app.bundleIdentifier, "org.example.app")
        XCTAssertEqual(app.category, .utilities)
        XCTAssertTrue(app.screenshots.isEmpty)
    }
}
