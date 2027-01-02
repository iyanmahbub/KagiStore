//
//  DevicePresenceLibraryTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

/// The Library's half of one device listing: what it keeps, what it refuses to
/// keep, and what it may say after a restart.
@MainActor
final class DevicePresenceLibraryTests: XCTestCase {
    private let device = "00008110-000A1B2C3D4E5F6G"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A throwaway Library index plus the device-listing record beside it.
    private struct LibraryFixture {
        let directory: URL
        var indexURL: URL { directory.appendingPathComponent("library.json") }
        var recordURL: URL { directory.appendingPathComponent("device-listing.json") }

        func makeStore() -> LibraryStore {
            let store = LibraryStore(inspector: IPAInspector(), fileURL: indexURL)
            store.load()
            return store
        }
    }

    private func makeFixture() -> LibraryFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("device-presence-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return LibraryFixture(directory: directory)
    }

    private func record(
        _ identifier: String = "com.example.app", version: String = "1.0"
    ) -> DeviceAppRecord {
        DeviceAppRecord(bundleIdentifier: identifier, name: "Example", versionString: version)
    }

    private func page(
        _ apps: [DeviceAppRecord], at: Date? = nil, complete: Bool = true
    ) -> DeviceListingPage {
        DeviceListingPage(
            provenance: DeviceListingProvenance(
                deviceUDID: device, sessionIdentifier: "session-opaque",
                retrievedAt: at ?? now,
                completeness: complete
                    ? .complete
                    : .incomplete(reason: "the device stopped answering")),
            apps: apps)
    }

    /// Mirrors what `AppEnvironment.refreshDevicePresence` hands the Library: one
    /// outcome and the snapshot it came from.
    @discardableResult
    private func apply(
        _ listing: DeviceAppListing, to store: LibraryStore, at date: Date? = nil
    ) -> DeviceListingApply {
        var snapshot = DevicePresenceSnapshot()
        let outcome = snapshot.apply(listing, now: date ?? now)
        store.applyDevicePresence(
            outcome, snapshot: snapshot, diagnostics: .unavailable, now: date ?? now)
        return outcome
    }

    // MARK: - A listing reconciles, a failure does not

    func testACompletePageMarksTheAppInstalledAndCurrent() {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = fixture.makeStore()
        apply(.listed(page([record(version: "2.0")])), to: store)

        let entry = store.entries.first { $0.bundleIdentifier == "com.example.app" }
        XCTAssertEqual(entry?.status, .installed)
        XCTAssertEqual(entry?.installedVersionString, "2.0")
        let answer = store.presenceAnswer(for: "com.example.app", now: now)
        XCTAssertEqual(answer.presence, .present(version: "2.0"))
        XCTAssertEqual(answer.freshness, .current)
    }

    func testAFailedRefreshKeepsTheRowAndSaysTheAnswerIsHistory() {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = fixture.makeStore()
        apply(.listed(page([record(version: "2.0")])), to: store)
        let failedAt = now.addingTimeInterval(60)
        apply(
            .unavailable(.staleSession, deviceUDID: device, at: failedAt),
            to: store, at: failedAt)

        let entry = store.entries.first { $0.bundleIdentifier == "com.example.app" }
        XCTAssertEqual(entry?.status, .installed, "a failed listing must not uninstall a row")
        XCTAssertEqual(entry?.installedVersionString, "2.0")

        let answer = store.presenceAnswer(for: "com.example.app", now: failedAt)
        XCTAssertEqual(answer.presence, .present(version: "2.0"))
        XCTAssertEqual(answer.freshness, .historical)
        XCTAssertEqual(answer.qualifier, "Last known")
        XCTAssertEqual(
            store.presence(for: "com.example.app", now: failedAt), .unknown(.listingUnavailable))
        XCTAssertTrue(
            store.deviceListingStatus(now: failedAt).contains("no listing"),
            store.deviceListingStatus(now: failedAt))
    }

    func testAnEmptyCompletePageEstablishesAbsenceWithoutAFailure() {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = fixture.makeStore()
        let later = now.addingTimeInterval(30)
        apply(.listed(page([record(version: "2.0")])), to: store)
        apply(.listed(page([], at: later)), to: store, at: later)

        let entry = store.entries.first { $0.bundleIdentifier == "com.example.app" }
        XCTAssertNil(entry?.installedVersionString)
        XCTAssertNil(entry?.lastError, "absence is not an error")
        XCTAssertNotEqual(entry?.status, .installed)
        XCTAssertEqual(
            store.presenceAnswer(for: "com.example.app", now: now.addingTimeInterval(30)).presence,
            .absent)
    }

    func testAnIncompletePageNeverClearsTheInstalledStatus() {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = fixture.makeStore()
        let later = now.addingTimeInterval(30)
        apply(.listed(page([record(version: "2.0")])), to: store)
        apply(.listed(page([], at: later, complete: false)), to: store, at: later)

        let entry = store.entries.first { $0.bundleIdentifier == "com.example.app" }
        XCTAssertEqual(entry?.status, .installed, "a partial page cannot uninstall a row")
        // The newest page is partial and does not name the app, so presence is
        // honestly unknown — a partial page can never say an app is gone.
        let answer = store.presenceAnswer(for: "com.example.app", now: later)
        XCTAssertEqual(answer.presence, .unknown(.listingIncomplete))
        XCTAssertEqual(answer.freshness, .current)
    }

    func testTheSamePageAppliedTwiceChangesNothing() {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = fixture.makeStore()
        let listing = DeviceAppListing.listed(page([record(version: "2.0")]))
        apply(listing, to: store)
        let first = store.entries
        apply(listing, to: store)
        XCTAssertEqual(store.entries, first)
        XCTAssertEqual(store.devicePresence.history?.listedAt, now)
    }

    // MARK: - Persistence

    func testTheRecordIsWrittenButTheAppsAreNot() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = fixture.makeStore()
        apply(.listed(page([record(version: "2.0")])), to: store)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.recordURL.path))

        let text = try String(contentsOf: fixture.recordURL, encoding: .utf8)
        XCTAssertFalse(text.contains("com.example.app"), "app identities are not persisted")
        for forbidden in ["password", "token", "pairing", "secret", "payload", "session-opaque"] {
            XCTAssertFalse(text.lowercased().contains(forbidden), forbidden)
        }
        XCTAssertTrue(text.contains(device), "the device identity is the point of the record")
    }

    func testAfterARestartOnlyHistoryIsKnown() {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = fixture.makeStore()
        apply(.listed(page([record(version: "2.0")])), to: store)

        let restarted = fixture.makeStore()
        XCTAssertNil(restarted.devicePresence.page, "the rows did not survive, by design")
        XCTAssertEqual(restarted.deviceListingHistory?.appCount, 1)
        XCTAssertEqual(restarted.deviceListingHistory?.deviceUDID, device)
        XCTAssertFalse(restarted.devicePresence.hasCurrentListing(now: now))
        XCTAssertEqual(
            restarted.presenceAnswer(for: "com.example.app", now: now).presence,
            .unknown(.historyOnly))
        XCTAssertEqual(
            restarted.devicePresence.refreshCurrencyLabel(now: now), "Last known")
        let entry = restarted.entries.first { $0.bundleIdentifier == "com.example.app" }
        XCTAssertEqual(entry?.status, .installed, "the Library index still knows the app")
    }

    func testARecordFromAnOlderBuildStillLoads() throws {
        let legacy = """
            {"deviceUDID":"\(device)","lastSuccessfulAt":"\(iso(now))",
             "lastAttemptAt":"\(iso(now))","appCount":3}
            """
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try Data(legacy.utf8).write(to: fixture.recordURL)

        let store = fixture.makeStore()
        XCTAssertEqual(store.deviceListingHistory?.appCount, 3)
        XCTAssertEqual(store.deviceListingHistory?.deviceUDID, device)
        XCTAssertEqual(
            store.presenceAnswer(for: "com.example.app", now: now).presence,
            .unknown(.historyOnly))
    }

    func testAnUnreadableRecordLeavesTheLibraryUsable() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try Data("not json".utf8).write(to: fixture.recordURL)
        let store = fixture.makeStore()
        XCTAssertNil(store.deviceListingHistory)
        XCTAssertEqual(
            store.presenceAnswer(for: "com.example.app", now: now).presence,
            .unknown(.neverListed))
    }

    private func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: date)
    }
}
