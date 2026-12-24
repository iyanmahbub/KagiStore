//
//  UpdateAdvertisingTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

/// Source update discovery is independent from signing readiness. Contextual
/// sign/export actions apply their own identity/profile prerequisites.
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

    func testUpdateDiscoveryAdvertisesTheNewerBuildWithoutSigningIdentity() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdates(catalog: catalog(newest: "2.0"))
        XCTAssertEqual(store.entries[0].updateAvailableVersion, "2.0")
        XCTAssertEqual(store.updatesAvailable.count, 1)
    }

    func testUpdateDiscoveryDoesNotRequireSigningIdentityAvailability() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdates(catalog: catalog(newest: "2.0"))
        XCTAssertEqual(store.entries[0].updateAvailableVersion, "2.0")
        XCTAssertEqual(store.updatesAvailable.count, 1)
    }

    func testSingleEntryUpdateDiscoveryUsesPublishedVersion() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdate(
            bundleIdentifier: "com.example.app",
            catalog: catalog(newest: "2.0"))
        XCTAssertEqual(store.entries[0].updateAvailableVersion, "2.0")
    }

    func testOlderOrMissingCatalogVersionClearsStaleUpdate() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdates(catalog: catalog(newest: "2.0"))
        store.checkForUpdates(
            catalog: catalog(newest: "1.0"))
        XCTAssertNil(store.entries[0].updateAvailableVersion)

        store.checkForUpdates(
            catalog: SourceCatalog(sources: []))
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
            catalog: SourceCatalog(sources: [first, second]))

        XCTAssertEqual(store.entries[0].updateAvailableVersion, "3.0")
        XCTAssertEqual(store.updatesAvailable.count, 1)
    }

    func testIgnoreAndResumeUpdateAdvertising() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdates(catalog: catalog(newest: "2.0"))
        store.ignoreUpdates(bundleIdentifier: "com.example.app")
        XCTAssertTrue(store.updatesAvailable.isEmpty)

        store.resumeUpdates(bundleIdentifier: "com.example.app")
        XCTAssertEqual(store.updatesAvailable.count, 1)
    }

    func testSkippedNewestReleaseRevealsRemainingNewerCandidate() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }
        let source = AppSource(
            id: URL(string: "https://sources.test/main")!, name: "Main",
            apps: [StoreApp(
                bundleIdentifier: "com.example.app", name: "Example",
                versions: [
                    AppVersion(versionString: "2.0", links: []),
                    AppVersion(versionString: "3.0", links: []),
                ])])
        let catalog = SourceCatalog(sources: [source])

        store.checkForUpdates(catalog: catalog)
        store.skipUpdate(bundleIdentifier: "com.example.app", version: "3.0")
        store.checkForUpdates(catalog: catalog)

        XCTAssertEqual(store.entries[0].updateAvailableVersion, "2.0")
        XCTAssertEqual(store.updatesAvailable.count, 1)
    }

    func testSkipAppliesOnlyToTheSkippedVersion() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdates(catalog: catalog(newest: "2.0"))
        store.skipUpdate(bundleIdentifier: "com.example.app", version: "2.0")
        XCTAssertTrue(store.updatesAvailable.isEmpty)

        store.checkForUpdates(
            catalog: catalog(newest: "3.0"))
        XCTAssertEqual(store.updatesAvailable.count, 1)
    }

    func testNoEntryOutsideTheCatalogIsTouched() throws {
        let (store, libraryURL) = try makeStore()
        defer { try? FileManager.default.removeItem(at: libraryURL) }

        store.checkForUpdate(
            bundleIdentifier: "com.missing.app",
            catalog: catalog(newest: "9.0"))
        XCTAssertEqual(store.entries[0].updateAvailableVersion, nil)
    }
}
