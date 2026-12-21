//
//  UpdateAdvertisingTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

/// Update advertising under the identity gate: a catalog newer build
/// is only announced when some stored identity could actually sign
/// it; otherwise every flag is cleared.
@MainActor
final class UpdateAdvertisingTests: XCTestCase {
    private func makeStore() throws -> (LibraryStore, URL) {
        let libraryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-\(UUID().uuidString).json")
        // Seed through persistence: the store owns its entry list.
        let entry = LibraryEntry(
            bundleIdentifier: "com.example.app",
            name: "Example",
            versionString: "1.0",
            origin: .file)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([entry]).write(to: libraryURL)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: libraryURL)
        store.load()
        return (store, libraryURL)
    }

    private func catalog(newest: String) -> SourceCatalog {
        SourceCatalog(sources: [
            AppSource(
                id: URL(string: "https://sources.test/main")!,
                name: "Main",
                apps: [
                    StoreApp(
                        bundleIdentifier: "com.example.app",
                        name: "Example",
                        versions: [
                            AppVersion(
                                versionString: newest,
                                links: [])
                        ])
                ])
        ])
    }

    func testUsableIdentityAdvertisesTheNewerBuild() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdates(
            catalog: catalog(newest: "2.0"),
            hasUsableIdentity: true)
        XCTAssertEqual(store.entries[0].updateAvailableVersion, "2.0")
        XCTAssertEqual(store.updatesAvailable.count, 1)
    }

    func testUnusableIdentityClearsEveryFlag() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdates(
            catalog: catalog(newest: "2.0"),
            hasUsableIdentity: true)
        XCTAssertEqual(store.entries[0].updateAvailableVersion, "2.0")

        store.checkForUpdates(
            catalog: catalog(newest: "2.0"),
            hasUsableIdentity: false)
        XCTAssertNil(
            store.entries[0].updateAvailableVersion,
            "a revoked or expired identity never advertises")
        XCTAssertTrue(store.updatesAvailable.isEmpty)
    }

    func testSingleEntryCheckHonoursTheGate() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdate(
            bundleIdentifier: "com.example.app",
            catalog: catalog(newest: "2.0"),
            hasUsableIdentity: false)
        XCTAssertNil(store.entries[0].updateAvailableVersion)

        store.checkForUpdate(
            bundleIdentifier: "com.example.app",
            catalog: catalog(newest: "2.0"),
            hasUsableIdentity: true)
        XCTAssertEqual(store.entries[0].updateAvailableVersion, "2.0")
    }

    func testOlderOrMissingCatalogVersionClearsStaleUpdate() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdates(
            catalog: catalog(newest: "2.0"),
            hasUsableIdentity: true)
        store.checkForUpdates(
            catalog: catalog(newest: "1.0"),
            hasUsableIdentity: true)
        XCTAssertNil(store.entries[0].updateAvailableVersion)

        store.checkForUpdates(
            catalog: SourceCatalog(sources: []),
            hasUsableIdentity: true)
        XCTAssertNil(store.entries[0].updateAvailableVersion)
    }

    func testMergedMultiSourceVersionsAdvertiseTheHighestBuild() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        let first = AppSource(
            id: URL(string: "https://sources.test/first")!, name: "First",
            apps: [
                StoreApp(
                    bundleIdentifier: "com.example.app", name: "Example",
                    versions: [AppVersion(versionString: "2.0", links: [])])
            ])
        let second = AppSource(
            id: URL(string: "https://sources.test/second")!, name: "Second",
            apps: [
                StoreApp(
                    bundleIdentifier: "com.example.app", name: "Example",
                    versions: [AppVersion(versionString: "3.0", links: [])])
            ])

        store.checkForUpdates(
            catalog: SourceCatalog(sources: [first, second]),
            hasUsableIdentity: true)

        XCTAssertEqual(store.entries[0].updateAvailableVersion, "3.0")
        XCTAssertEqual(store.updatesAvailable.count, 1)
    }

    func testIgnoreAndResumeUpdateAdvertising() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdates(
            catalog: catalog(newest: "2.0"),
            hasUsableIdentity: true)
        store.ignoreUpdates(bundleIdentifier: "com.example.app")
        XCTAssertTrue(store.updatesAvailable.isEmpty)

        store.resumeUpdates(bundleIdentifier: "com.example.app")
        XCTAssertEqual(store.updatesAvailable.count, 1)
    }

    func testSkipAppliesOnlyToTheSkippedVersion() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdates(
            catalog: catalog(newest: "2.0"),
            hasUsableIdentity: true)
        store.skipUpdate(bundleIdentifier: "com.example.app", version: "2.0")
        XCTAssertTrue(store.updatesAvailable.isEmpty)

        store.checkForUpdates(
            catalog: catalog(newest: "3.0"),
            hasUsableIdentity: true)
        XCTAssertEqual(store.updatesAvailable.count, 1)
    }

    func testNoEntryOutsideTheCatalogIsTouched() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdate(
            bundleIdentifier: "com.missing.app",
            catalog: catalog(newest: "9.0"),
            hasUsableIdentity: true)
        XCTAssertEqual(store.entries[0].updateAvailableVersion, nil)
    }
}
