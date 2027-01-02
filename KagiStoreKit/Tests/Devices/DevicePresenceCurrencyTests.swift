//
//  DevicePresenceCurrencyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Current presence versus last-known presence, and the one gate an operation
/// may use to reach `deviceReported`.
final class DevicePresenceCurrencyTests: XCTestCase {
    private let device = "00008110-000A1B2C3D4E5F6G"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(
        _ identifier: String = "com.example.app", version: String = "1.0"
    ) -> DeviceAppRecord {
        DeviceAppRecord(bundleIdentifier: identifier, name: "Example", versionString: version)
    }

    private func page(
        _ apps: [DeviceAppRecord],
        device: String? = nil,
        at: Date? = nil,
        complete: Bool = true,
        session: String? = nil
    ) -> DeviceListingPage {
        DeviceListingPage(
            provenance: DeviceListingProvenance(
                deviceUDID: device ?? self.device,
                sessionIdentifier: session,
                retrievedAt: at ?? now,
                completeness: complete
                    ? .complete
                    : .incomplete(reason: "the device stopped answering")),
            apps: apps)
    }

    private func appliedSnapshot(
        _ page: DeviceListingPage
    ) -> DevicePresenceSnapshot {
        var snapshot = DevicePresenceSnapshot()
        snapshot.apply(.listed(page), now: page.retrievedAt)
        return snapshot
    }

    // MARK: - Current versus last known

    func testAFreshPageAnswersAsCurrent() {
        let snapshot = appliedSnapshot(page([record(version: "2.1")]))
        let answer = snapshot.presenceAnswer(of: "com.example.app", now: now)
        XCTAssertEqual(answer.presence, .present(version: "2.1"))
        XCTAssertEqual(answer.freshness, .current)
        XCTAssertTrue(answer.isCurrent)
        XCTAssertNil(answer.qualifier, "a current answer needs no history badge")
        XCTAssertEqual(answer.title, "Present")
        XCTAssertEqual(answer.deviceUDID, device)
        XCTAssertEqual(answer.listedAt, now)
    }

    func testCompletePageDoesNotTreatANonSideloadedRecordAsInstalled() {
        let systemRecord = DeviceAppRecord(
            bundleIdentifier: "com.example.app", name: "Example",
            versionString: "9.0", isSideloaded: false)
        let snapshot = appliedSnapshot(page([systemRecord]))

        XCTAssertEqual(snapshot.presence(of: "com.example.app", now: now), .absent)
        XCTAssertEqual(snapshot.lastKnownPresence(of: "com.example.app"), .absent)
    }

    func testIncompletePageDoesNotTreatANonSideloadedRecordAsPresent() {
        let systemRecord = DeviceAppRecord(
            bundleIdentifier: "com.example.app", name: "Example",
            versionString: "9.0", isSideloaded: false)
        let snapshot = appliedSnapshot(page([systemRecord], complete: false))

        XCTAssertEqual(
            snapshot.presence(of: "com.example.app", now: now),
            .unknown(.listingIncomplete))
        XCTAssertNil(snapshot.lastKnownPresence(of: "com.example.app"))
    }

    func testAnOldPageAnswersAsLastKnownRatherThanAbsent() {
        let snapshot = appliedSnapshot(page([record(version: "2.1")]))
        let later = now.addingTimeInterval(DeviceAppListing.defaultMaximumAge + 60)
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app", now: later), .unknown(.listingStale))
        let answer = snapshot.presenceAnswer(of: "com.example.app", now: later)
        XCTAssertEqual(answer.presence, .present(version: "2.1"))
        XCTAssertEqual(answer.freshness, .historical)
        XCTAssertEqual(answer.qualifier, "Last known")
        XCTAssertTrue(answer.detail.contains("history"))
        XCTAssertFalse(snapshot.hasCurrentListing(now: later))
        XCTAssertEqual(snapshot.refreshCurrencyLabel(now: later), "Last known")
    }

    func testAnOldCompletePageWithoutTheAppIsLastKnownAbsent() {
        let snapshot = appliedSnapshot(page([record("com.example.other")]))
        let later = now.addingTimeInterval(DeviceAppListing.defaultMaximumAge + 1)
        let answer = snapshot.presenceAnswer(of: "com.example.app", now: later)
        XCTAssertEqual(answer.presence, .absent)
        XCTAssertEqual(answer.freshness, .historical)
    }

    func testAnOldIncompletePageCannotSayAnAppIsGone() {
        let snapshot = appliedSnapshot(
            page([record("com.example.other")], complete: false))
        let later = now.addingTimeInterval(DeviceAppListing.defaultMaximumAge + 1)
        let answer = snapshot.presenceAnswer(of: "com.example.app", now: later)
        XCTAssertEqual(answer.presence, .unknown(.listingStale))
        XCTAssertEqual(answer.freshness, .current)
        XCTAssertNil(answer.listedAt)
    }

    func testAFailedRefreshKeepsThePageAsHistory() {
        var snapshot = appliedSnapshot(page([record(version: "3.0")]))
        let failedAt = now.addingTimeInterval(30)
        snapshot.apply(.unavailable(.staleSession, deviceUDID: device, at: failedAt), now: failedAt)

        XCTAssertEqual(
            snapshot.presence(of: "com.example.app", now: failedAt),
            .unknown(.listingUnavailable))
        let answer = snapshot.presenceAnswer(of: "com.example.app", now: failedAt)
        XCTAssertEqual(answer.presence, .present(version: "3.0"))
        XCTAssertEqual(answer.freshness, .historical)
        XCTAssertFalse(snapshot.hasCurrentListing(now: failedAt))
        // The failure is reported, and the last success is not overwritten by it.
        XCTAssertEqual(snapshot.lastUnavailability, .staleSession)
        XCTAssertEqual(snapshot.history?.listedAt, now)
        XCTAssertTrue(snapshot.refreshStatus(now: failedAt).contains("no listing"))
    }

    func testARefusedRefreshLeavesTheCurrencyToTheFailedAttempt() {
        var snapshot = appliedSnapshot(page([record()]))
        let attemptAt = now.addingTimeInterval(10)
        snapshot.apply(
            .listed(page([record()], device: "OTHER-DEVICE", at: attemptAt)),
            expectation: DeviceListingExpectation(deviceUDID: device),
            now: attemptAt)
        XCTAssertEqual(snapshot.lastRejection?.reason, .wrongDevice)
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app", now: now.addingTimeInterval(10)),
            .unknown(.deviceMismatch))
        XCTAssertFalse(snapshot.hasCurrentListing(now: now.addingTimeInterval(10)))
        XCTAssertEqual(snapshot.refreshCurrencyLabel(now: now.addingTimeInterval(10)), "Last known")
    }

    func testNothingListedIsNotHistory() {
        let snapshot = DevicePresenceSnapshot()
        let answer = snapshot.presenceAnswer(of: "com.example.app", now: now)
        XCTAssertEqual(answer.presence, .unknown(.neverListed))
        XCTAssertEqual(answer.freshness, .current)
        XCTAssertNil(snapshot.lastKnownPresence(of: "com.example.app"))
        XCTAssertEqual(snapshot.refreshCurrencyLabel(now: now), "Nothing known yet")
        XCTAssertEqual(
            snapshot.refreshStatus(now: now), "No refresh has been attempted yet.")
    }

    func testAnOlderPageArrivingLateDoesNotRewindTheHistory() {
        var snapshot = appliedSnapshot(page([record(version: "2.0")]))
        let newerAt = now.addingTimeInterval(60)
        snapshot.apply(
            .listed(page([record("com.example.two", version: "1.0")], at: newerAt)),
            now: newerAt)
        let olderAt = now.addingTimeInterval(-60)
        let outcome = snapshot.apply(
            .listed(page([record(version: "0.9")], at: olderAt)), now: newerAt)

        guard case .ignoredOutOfOrder = outcome else {
            return XCTFail("an older page must not replace a newer one: \(outcome)")
        }
        XCTAssertEqual(snapshot.history?.listedAt, newerAt)
        XCTAssertEqual(snapshot.history?.appCount, 1)
        XCTAssertEqual(
            snapshot.presenceAnswer(of: "com.example.two", now: newerAt).presence,
            .present(version: "1.0"))
        XCTAssertEqual(
            snapshot.presenceAnswer(of: "com.example.app", now: newerAt).presence, .absent)
    }

    func testTheHistoryKeepsTheDeviceItCameFrom() {
        let snapshot = appliedSnapshot(page([record()]))
        XCTAssertEqual(snapshot.history?.deviceUDID, device)
        XCTAssertEqual(snapshot.history?.listedAt, now)
        XCTAssertEqual(snapshot.history?.completeness, "Complete listing")
        let other = appliedSnapshot(page([record()], device: "OTHER-DEVICE"))
        XCTAssertEqual(other.history?.deviceUDID, "OTHER-DEVICE")
    }

    // MARK: - History after a restart

    func testARestoredRecordIsHistoryAndNeverCurrent() throws {
        let snapshot = appliedSnapshot(page([record(), record("com.example.two")]))
        let record = DeviceListingRecord(snapshot: snapshot)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let restored = try decoder.decode(
            DeviceListingRecord.self, from: encoder.encode(record)
        ).restoredSnapshot

        XCTAssertNil(restored.page, "the app rows are deliberately not persisted")
        XCTAssertEqual(restored.history?.appCount, 2)
        XCTAssertEqual(restored.history?.deviceUDID, device)
        XCTAssertEqual(restored.history?.listedAt, now)
        XCTAssertEqual(
            restored.presence(of: "com.example.app", now: now), .unknown(.historyOnly))
        XCTAssertEqual(
            restored.presenceAnswer(of: "com.example.app", now: now).presence,
            .unknown(.historyOnly))
        XCTAssertFalse(restored.hasCurrentListing(now: now))
        XCTAssertFalse(
            restored.canClaimAbsence(now: now), "history never supports an absence claim")
        XCTAssertNil(restored.lastUnavailability, "a record must not invent a failure")
        let summary = restored.history?.summary ?? ""
        XCTAssertTrue(summary.contains("2 apps"), summary)
        XCTAssertTrue(summary.contains("history"), summary)
        XCTAssertFalse(summary.contains("com.example.app"), "no app identities in history")
    }

    func testTheHistoryLineStaysSecretFree() throws {
        let snapshot = appliedSnapshot(
            page([record(), record("com.example.two", version: "9.9")]))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let text = String(
            decoding: try encoder.encode(DeviceListingRecord(snapshot: snapshot)), as: UTF8.self)
        for forbidden in [
            "com.example", "password", "token", "pairing", "secret", "payload", "private",
        ] {
            XCTAssertFalse(text.lowercased().contains(forbidden), forbidden)
        }
        let summary = snapshot.history?.summary ?? ""
        for forbidden in ["com.example", "password", "token", "pairing"] {
            XCTAssertFalse(summary.lowercased().contains(forbidden), forbidden)
        }
    }

    // MARK: - The device-report gate

    private func operation(
        bundleIdentifier: String? = "com.example.app",
        deviceUDID: String? = nil,
        state: InstallOperationState = .awaitingDeviceEvidence
    ) -> InstallOperation {
        InstallOperation(
            id: UUID(), title: "Example", bundleIdentifier: bundleIdentifier,
            deviceUDID: deviceUDID, route: "export", state: state)
    }

    func testOnlyACompletePageNamingTheAppAllowsAReport() {
        let accepted = appliedSnapshot(page([record(version: "4.2")]))
        guard let page = accepted.page else { return XCTFail("expected an accepted page") }
        let report = operation(deviceUDID: device).deviceReport(in: page)
        XCTAssertEqual(report?.bundleIdentifier, "com.example.app")
        XCTAssertEqual(report?.version, "4.2")
    }

    func testAnIncompletePageNeverAllowsAReport() {
        let snapshot = appliedSnapshot(page([record(version: "4.2")], complete: false))
        guard let page = snapshot.page else { return XCTFail("expected an accepted page") }
        XCTAssertNil(operation(deviceUDID: device).deviceReport(in: page))
    }

    func testAPageWithoutAVersionNeverAllowsAReport() {
        let snapshot = appliedSnapshot(page([record(version: "  ")]))
        guard let page = snapshot.page else { return XCTFail("expected an accepted page") }
        XCTAssertNil(operation(deviceUDID: device).deviceReport(in: page))
    }

    func testAPageWithoutTheAppNeverAllowsAReport() {
        let snapshot = appliedSnapshot(page([record("com.example.other", version: "1.0")]))
        guard let page = snapshot.page else { return XCTFail("expected an accepted page") }
        XCTAssertNil(
            operation(deviceUDID: device).deviceReport(in: page),
            "an absent app is not an install and not a failure")
    }

    func testAnOperationWithoutABundleIdentifierCannotMatch() {
        let snapshot = appliedSnapshot(page([record(version: "1.0")]))
        guard let page = snapshot.page else { return XCTFail("expected an accepted page") }
        XCTAssertNil(operation(bundleIdentifier: nil, deviceUDID: device).deviceReport(in: page))
    }

    func testAPageForAnotherDeviceNeverAllowsAReport() {
        let snapshot = appliedSnapshot(page([record(version: "1.0")], device: "OTHER-DEVICE"))
        guard let page = snapshot.page else { return XCTFail("expected an accepted page") }
        XCTAssertNil(operation(deviceUDID: device).deviceReport(in: page))
    }

    func testAnOperationPastDeliveryButNotAwaitingEvidenceCannotReport() {
        let snapshot = appliedSnapshot(page([record(version: "1.0")]))
        guard let page = snapshot.page else { return XCTFail("expected an accepted page") }
        XCTAssertNil(
            operation(deviceUDID: device, state: .queued).deviceReport(in: page),
            "a device report is only legal from the evidence stage")
        XCTAssertNil(
            operation(deviceUDID: device, state: .handedOff).deviceReport(in: page),
            "a handoff is not an install, even when the device later names the app")
    }

    func testAnUnavailableListingNeverReachesTheGate() {
        var snapshot = DevicePresenceSnapshot()
        snapshot.apply(.unavailable(.noSupportedTransport, deviceUDID: nil, at: now), now: now)
        XCTAssertNil(snapshot.page)
        let pending = operation(deviceUDID: device)
        XCTAssertNil(pending.deviceReportedVersion)
        XCTAssertEqual(pending.state, .awaitingDeviceEvidence)
    }

    func testTheGateAndTheRecordAgreeOnTheSamePage() {
        let snapshot = appliedSnapshot(page([record(version: "5.0")]))
        guard let page = snapshot.page else { return XCTFail("expected an accepted page") }
        var reported = operation(deviceUDID: device)
        guard let report = reported.deviceReport(in: page) else {
            return XCTFail("a complete page naming the app should allow a report")
        }
        XCTAssertTrue(
            reported.recordDeviceReport(
                bundleIdentifier: report.bundleIdentifier, version: report.version))
        XCTAssertEqual(reported.state, .deviceReported)
        XCTAssertEqual(reported.deviceReportedVersion, "5.0")
        XCTAssertNil(reported.deviceReport(in: page), "a reported operation cannot report twice")
    }
}
