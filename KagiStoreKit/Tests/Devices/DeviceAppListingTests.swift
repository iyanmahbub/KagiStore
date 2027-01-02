//
//  DeviceAppListingTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class DeviceAppListingTests: XCTestCase {
    private let device = "00008110-000A1B2C3D4E5F6G"

    private func record(
        _ identifier: String = "com.example.app", version: String = "1.0",
        build: String? = "100"
    ) -> DeviceAppRecord {
        DeviceAppRecord(
            bundleIdentifier: identifier, name: "Example",
            versionString: version, buildVersion: build)
    }

    private func page(
        _ apps: [DeviceAppRecord],
        device: String? = nil,
        at: Date = Date(),
        complete: Bool = true,
        session: String? = nil
    ) -> DeviceListingPage {
        DeviceListingPage(
            provenance: DeviceListingProvenance(
                deviceUDID: device ?? self.device,
                sessionIdentifier: session,
                retrievedAt: at,
                completeness: complete
                    ? .complete
                    : .incomplete(reason: "the device stopped answering")),
            apps: apps)
    }

    // MARK: - Contract

    func testUnavailableIsNotAnEmptyListing() {
        let listing = DeviceAppListing.unavailable(
            .noSupportedTransport, deviceUDID: nil, at: Date())
        XCTAssertTrue(listing.apps.isEmpty)
        XCTAssertNil(listing.page)
        XCTAssertEqual(listing.unavailability, .noSupportedTransport)
        XCTAssertFalse(DeviceInstallEvidence.canClaimAbsence(from: listing))
        XCTAssertTrue(listing.summary.contains("not available"))
    }

    func testAnEmptyCompletePageIsAClaimTheDeviceMade() {
        let listing = DeviceAppListing.listed(page([]))
        XCTAssertTrue(DeviceInstallEvidence.canClaimAbsence(from: listing))
        XCTAssertTrue(
            listing.summary.contains("0 apps"),
            "an empty page must be described as a page: \(listing.summary)")
    }

    func testAnIncompletePageCannotEstablishAbsence() {
        let listing = DeviceAppListing.listed(page([], complete: false))
        var mutable = DevicePresenceSnapshot()
        let outcome = mutable.apply(listing)
        guard case .applied = outcome else { return XCTFail("the page is usable, if partial") }
        XCTAssertFalse(mutable.canClaimAbsence())
        XCTAssertEqual(
            mutable.presence(of: "com.example.app"), .unknown(.listingIncomplete))
    }

    func testAnIncompletePageStillKnowsWhatItSaw() {
        let listing = DeviceAppListing.listed(page([record()], complete: false))
        var snapshot = DevicePresenceSnapshot()
        snapshot.apply(listing)
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"), .present(version: "1.0"))
    }

    // MARK: - Presence

    func testPresenceIsUnknownBeforeAnyListing() {
        XCTAssertEqual(
            DevicePresenceSnapshot.empty.presence(of: "com.example.app"),
            .unknown(.neverListed))
        XCTAssertFalse(DevicePresenceSnapshot.empty.canClaimAbsence())
    }

    func testACompleteListingEstablishesPresentAndAbsent() {
        var snapshot = DevicePresenceSnapshot()
        snapshot.apply(.listed(page([record()])))
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"), .present(version: "1.0"))
        XCTAssertEqual(snapshot.presence(of: "com.other.app"), .absent)
    }

    func testAnUnavailableAttemptMakesPresenceUnknown() {
        var snapshot = DevicePresenceSnapshot()
        snapshot.apply(.listed(page([record()])))
        snapshot.apply(.unavailable(.unauthenticated, deviceUDID: device, at: Date()))
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"),
            .unknown(.listingUnavailable))
        XCTAssertFalse(snapshot.canClaimAbsence())
    }

    func testAStaleListingIsHistoryNotPresence() {
        let old = Date().addingTimeInterval(-3_600)
        var snapshot = DevicePresenceSnapshot()
        snapshot.apply(.listed(page([record()], at: old)), now: old)
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"), .unknown(.listingStale))
        XCTAssertFalse(snapshot.canClaimAbsence())
    }

    func testInstalledRecordKeepsMarketingAndBuildVersionsSeparate() throws {
        let app = record(version: "2.4", build: "204")
        XCTAssertEqual(app.versionString, "2.4")
        XCTAssertEqual(app.buildVersion, "204")

        let data = try JSONEncoder().encode(app)
        let decoded = try JSONDecoder().decode(DeviceAppRecord.self, from: data)
        XCTAssertEqual(decoded.versionString, "2.4")
        XCTAssertEqual(decoded.buildVersion, "204")
    }

    func testLegacyInstalledRecordWithoutBuildVersionStillDecodes() throws {
        let legacy = """
            {"bundleIdentifier":"com.example.app","name":"Example",
             "versionString":"1.0","isSideloaded":true}
            """
        let decoded = try JSONDecoder().decode(
            DeviceAppRecord.self, from: Data(legacy.utf8))
        XCTAssertNil(decoded.buildVersion)
    }

    func testAVersionlessRecordIsPresentWithoutAVersion() {
        var snapshot = DevicePresenceSnapshot()
        snapshot.apply(.listed(page([record(version: "  ")])))
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"), .present(version: nil))
        // Presence without a version is not installation evidence.
        XCTAssertEqual(
            DeviceInstallEvidence.evidence(
                for: record(version: "  ")),
            nil)
    }

    func testPresenceMatchesTheExactBundleIdentifier() {
        var snapshot = DevicePresenceSnapshot()
        snapshot.apply(.listed(page([record("com.example.app")])))
        XCTAssertEqual(snapshot.presence(of: "com.example.other"), .absent)
        XCTAssertEqual(snapshot.presence(of: "com.example"), .absent)
    }

    // MARK: - Acceptance

    func testAWrongDeviceIsRejected() {
        let listing = DeviceAppListing.listed(page([record()], device: "OTHER"))
        let result = listing.accepted(
            expectation: DeviceListingExpectation(deviceUDID: device))
        guard case .failure(let rejection) = result else {
            return XCTFail("a page from another device must be refused")
        }
        XCTAssertEqual(rejection.reason, .wrongDevice)

        var snapshot = DevicePresenceSnapshot()
        let outcome = snapshot.apply(
            listing, expectation: DeviceListingExpectation(deviceUDID: device))
        guard case .rejected = outcome else { return XCTFail("expected a rejection") }
        XCTAssertNil(snapshot.page)
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"), .unknown(.deviceMismatch))
    }

    func testADifferentSessionIsRejected() {
        let listing = DeviceAppListing.listed(page([record()], session: "session-b"))
        let result = listing.accepted(
            expectation: DeviceListingExpectation(sessionIdentifier: "session-a"))
        guard case .failure(let rejection) = result else {
            return XCTFail("a page from another session must be refused")
        }
        XCTAssertEqual(rejection.reason, .sessionMismatch)
    }

    func testAStalePageIsRejected() {
        let old = Date().addingTimeInterval(-600)
        let listing = DeviceAppListing.listed(page([record()], at: old))
        let result = listing.accepted(
            expectation: DeviceListingExpectation(maximumAge: 60), now: Date())
        guard case .failure(let rejection) = result else {
            return XCTFail("an expired page must be refused")
        }
        XCTAssertEqual(rejection.reason, .stale)
    }

    func testAnUnavailableListingCannotBeAccepted() {
        let listing = DeviceAppListing.unavailable(
            .capabilityNotNegotiated, deviceUDID: device, at: Date())
        guard case .failure(let rejection) = listing.accepted() else {
            return XCTFail("an unavailable listing is not a page")
        }
        XCTAssertEqual(rejection.reason, .unavailable)
    }

    // MARK: - Duplicate and out-of-order pages

    func testTheSamePageArrivingTwiceChangesNothing() {
        let now = Date()
        let listing = DeviceAppListing.listed(page([record()], at: now))
        var snapshot = DevicePresenceSnapshot()
        XCTAssertEqual(snapshot.apply(listing, now: now), .applied(page: listing.page!))
        guard case .ignoredDuplicate = snapshot.apply(listing, now: now) else {
            return XCTFail("a repeated page is a duplicate")
        }
    }

    func testAnOlderPageArrivingLateChangesNothing() {
        let newer = Date()
        let older = newer.addingTimeInterval(-30)
        var snapshot = DevicePresenceSnapshot()
        snapshot.apply(.listed(page([record(version: "2.0")], at: newer)), now: newer)
        let outcome = snapshot.apply(
            .listed(page([record(version: "1.0")], at: older)), now: newer)
        guard case .ignoredOutOfOrder = outcome else {
            return XCTFail("an older page must not replace a newer one")
        }
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"), .present(version: "2.0"))
    }

    // MARK: - Installation evidence

    func testEvidenceNeedsACompletePageAndAVersion() {
        XCTAssertTrue(
            DeviceInstallEvidence.evidence(in: page([record()])).isEmpty == false)
        XCTAssertTrue(
            DeviceInstallEvidence.evidence(in: page([record()], complete: false)).isEmpty,
            "an incomplete page must not support installation evidence")
        XCTAssertTrue(
            DeviceInstallEvidence.evidence(in: page([record(version: " ")])).isEmpty)
        XCTAssertTrue(
            DeviceInstallEvidence.evidence(in: page([])).isEmpty,
            "an empty page is absence, never success")
    }

    func testEvidenceCarriesTheExactIdentity() {
        guard
            case .deviceReported(let identifier, let version)? =
                DeviceInstallEvidence.evidence(in: page([record()]))["com.example.app"]
        else { return XCTFail("expected device evidence") }
        XCTAssertEqual(identifier, "com.example.app")
        XCTAssertEqual(version, "1.0")
        XCTAssertTrue(
            DeviceInstallEvidence.report(for: "com.example.app", in: page([record()]))
                .isInstalled)
        XCTAssertFalse(
            DeviceInstallEvidence.report(for: "com.example.app", in: page([])).isInstalled)
    }

    // MARK: - Persistence

    func testTheRecordKeepsIdentityAndTimeButNotTheApps() throws {
        var snapshot = DevicePresenceSnapshot()
        snapshot.apply(.listed(page([record()])))
        let record = DeviceListingRecord(snapshot: snapshot)
        XCTAssertEqual(record.deviceUDID, device)
        XCTAssertEqual(record.appCount, 1)
        XCTAssertNotNil(record.lastSuccessfulAt)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("com.example.app"), "app identities are not persisted")
        for secret in ["password", "token", "pairing", "payload"] {
            XCTAssertFalse(text.lowercased().contains(secret), secret)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(DeviceListingRecord.self, from: data)
        XCTAssertEqual(decoded, record)
        XCTAssertNil(decoded.restoredSnapshot.page)
        // A successful listing that did not survive as app rows is history. It is
        // not a failed session, and it is not current presence either.
        XCTAssertEqual(
            decoded.restoredSnapshot.presence(of: "com.example.app"),
            .unknown(.historyOnly))
        XCTAssertEqual(decoded.restoredSnapshot.history?.appCount, 1)
        XCTAssertEqual(decoded.restoredSnapshot.history?.deviceUDID, device)
        XCTAssertFalse(decoded.restoredSnapshot.hasCurrentListing())
    }

    func testARecordFromAnOlderBuildStillDecodes() throws {
        let legacy = """
            {"deviceUDID":"DEVICE-1","lastSuccessfulAt":"2026-01-01T00:00:00Z",
             "lastAttemptAt":"2026-01-01T00:00:00Z","appCount":3}
            """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(
            DeviceListingRecord.self, from: Data(legacy.utf8))
        XCTAssertEqual(record.deviceUDID, "DEVICE-1")
        XCTAssertEqual(record.schemaVersion, 0)
        XCTAssertNil(record.lastUnavailability)
    }
}
