//
//  InstalledAppReconciliationTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class InstalledAppReconciliationTests: XCTestCase {
    func testReconciliationUpsertsSideloadedAppsWithoutLosingPackageURLs() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("reconcile-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("kept.ipa")
        let existing = LibraryEntry(
            bundleIdentifier: "com.example.kept",
            name: "Old name", versionString: "1.0",
            origin: .file, packageURL: package)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([existing]).write(to: file)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: file)
        store.load()

        let changed = store.reconcile(
            page: DeviceListingPage(
                provenance: DeviceListingProvenance(deviceUDID: "device-1"),
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.kept",
                        name: "Device name", versionString: "2.0"),
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.new",
                        name: "New app", versionString: "1.2"),
                    DeviceAppRecord(
                        bundleIdentifier: "com.apple.system",
                        name: "System app", versionString: "1.0",
                        isSideloaded: false),
                ]))

        XCTAssertEqual(changed, 2)
        XCTAssertEqual(store.entries.count, 2)
        let kept = try XCTUnwrap(
            store.entries.first {
                $0.bundleIdentifier == "com.example.kept"
            })
        XCTAssertEqual(kept.name, "Device name")
        XCTAssertEqual(kept.versionString, "2.0")
        XCTAssertEqual(kept.packageURL, package)
        XCTAssertEqual(kept.status, .installed)
        let added = try XCTUnwrap(
            store.entries.first {
                $0.bundleIdentifier == "com.example.new"
            })
        XCTAssertEqual(added.origin, .link)
        XCTAssertNil(added.packageURL)
    }

    func testCompleteListingDoesNotCountNonSideloadedBundleAsInstalledPresence() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("reconcile-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let package = FileManager.default.temporaryDirectory.appendingPathComponent("kept.ipa")
        let expiry = Date(timeIntervalSince1970: 1_900_000_000)
        let existing = LibraryEntry(
            bundleIdentifier: "com.example.kept", name: "Kept",
            versionString: "2.0", origin: .file, packageURL: package,
            status: .installed, installedVersionString: "2.0",
            profileExpiry: expiry, signedWith: "Example Team")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([existing]).write(to: file)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: file)
        store.load()

        let changed = store.reconcile(
            page: DeviceListingPage(
                provenance: DeviceListingProvenance(deviceUDID: "device-1"),
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.kept", name: "Kept",
                        versionString: "2.0", isSideloaded: false)
                ]))

        XCTAssertEqual(changed, 1)
        let restored = try XCTUnwrap(store.entries.first)
        XCTAssertEqual(restored.status, .ready)
        XCTAssertNil(restored.installedVersionString)
        XCTAssertEqual(restored.packageURL, package)
        XCTAssertEqual(restored.profileExpiry, expiry)
        XCTAssertEqual(restored.signedWith, "Example Team")
    }

    func testRepeatedIdenticalCompleteListingIsIdempotent() {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("reconcile-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LibraryStore(inspector: IPAInspector(), fileURL: file)
        let page = DeviceListingPage(
            provenance: DeviceListingProvenance(deviceUDID: "device-1"),
            apps: [
                DeviceAppRecord(
                    bundleIdentifier: "com.example.app", name: "Example",
                    versionString: "1.0")
            ])

        XCTAssertEqual(store.reconcile(page: page), 1)
        let revisionAfterFirstApply = store.revision
        XCTAssertEqual(store.reconcile(page: page), 0)
        XCTAssertEqual(store.revision, revisionAfterFirstApply)
        XCTAssertEqual(store.entries.count, 1)
    }

    func testIncompleteListingNeverClearsPreviouslyInstalledApps() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("reconcile-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let existing = LibraryEntry(
            bundleIdentifier: "com.example.app", name: "Example",
            versionString: "1.0", origin: .file,
            status: .installed, installedVersionString: "1.0")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([existing]).write(to: file)
        let store = LibraryStore(inspector: IPAInspector(), fileURL: file)
        store.load()

        let incomplete = DeviceListingPage(
            provenance: DeviceListingProvenance(
                deviceUDID: "device-1",
                completeness: .incomplete(reason: "partial response")),
            apps: [])
        XCTAssertEqual(store.reconcile(page: incomplete), 0)
        XCTAssertEqual(store.entries.first?.status, .installed)
        XCTAssertEqual(store.entries.first?.installedVersionString, "1.0")
    }

    func testDuplicateDeviceRecordsDoNotCreateDuplicateLibraryRows() {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("reconcile-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LibraryStore(inspector: IPAInspector(), fileURL: file)
        let app = DeviceAppRecord(
            bundleIdentifier: "com.example.app",
            name: "Example", versionString: "1.0")

        XCTAssertEqual(
            store.reconcile(
                page: DeviceListingPage(
                    provenance: DeviceListingProvenance(deviceUDID: "device-1"),
                    apps: [app, app])),
            1)
        XCTAssertEqual(
            store.entries.filter {
                $0.bundleIdentifier == app.bundleIdentifier
            }.count, 1)
    }
}
