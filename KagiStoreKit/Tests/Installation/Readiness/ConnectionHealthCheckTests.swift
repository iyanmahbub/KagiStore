//
//  ConnectionHealthCheckTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// The "Fix My Connection" state machine and the server ranking it switches with.
final class ConnectionHealthCheckTests: XCTestCase {
    func testTheChecklistStartsIdleAndUnfinished() {
        let checklist = ConnectionChecklist()
        XCTAssertEqual(checklist.checks.count, 4)
        XCTAssertEqual(checklist.nextPending, .network)
        XCTAssertFalse(checklist.isFinished)
        XCTAssertTrue(checklist.isHealthy)
        XCTAssertTrue(checklist.failures.isEmpty)
        XCTAssertTrue(checklist.summary.hasSuffix("…"))
    }

    func testChecksRunInOrderAndNeverAhead() {
        var checklist = ConnectionChecklist()
        XCTAssertEqual(checklist.nextPending, .network)

        checklist[.network].settle(.passed, detail: "Wi-Fi")
        XCTAssertEqual(checklist.nextPending, .pairing)

        checklist[.pairing].settle(.failed, detail: "No pairing record", remedy: "Import a pairing file")
        XCTAssertEqual(checklist.nextPending, .tunnel)

        checklist[.tunnel].settle(.passed, detail: "127.0.0.1:51820 answers")
        XCTAssertEqual(checklist.nextPending, .anisette)

        checklist[.anisette].settle(.passed, detail: "210 ms")
        XCTAssertTrue(checklist.isFinished)
        XCTAssertTrue(checklist.isHealthy)
        XCTAssertEqual(checklist.nextPending, nil)
        XCTAssertTrue(checklist.summary.contains("Everything works"))
    }

    func testARunningCheckIsNotTerminal() {
        var checklist = ConnectionChecklist()
        checklist[.network].settle(.running, detail: "Measuring…")
        XCTAssertEqual(checklist.nextPending, .network)
        XCTAssertFalse(checklist.isFinished)
    }

    func testAFailureCarriesItsRemedyAndAPassDropsIt() {
        var checklist = ConnectionChecklist()
        checklist[.network].settle(
            .failed, detail: "No network", remedy: "Join a Wi-Fi network")
        XCTAssertEqual(checklist[.network].remedy, "Join a Wi-Fi network")
        XCTAssertTrue(checklist[.network].verdict.isFailure)

        // A stale remedy on a passing check would offer to fix what works.
        checklist[.network].settle(.passed, detail: "Wi-Fi", remedy: "Join a Wi-Fi network")
        XCTAssertNil(checklist[.network].remedy)
    }

    func testWarningsAreHealthyButNoticed() {
        var checklist = ConnectionChecklist()
        checklist[.network].settle(.warning, detail: "Personal Hotspot is metered")
        checklist[.pairing].settle(.passed, detail: "Record valid")
        checklist[.tunnel].settle(.passed, detail: "Loopback answers")
        checklist[.anisette].settle(.passed, detail: "180 ms")

        XCTAssertTrue(checklist.isHealthy)
        XCTAssertEqual(checklist.warnings.count, 1)
        XCTAssertTrue(checklist.summary.contains("worth noticing"))
    }

    func testStoredPairingAndLocalListenerWarningsDoNotClaimADeviceSession() {
        var checklist = ConnectionChecklist()
        checklist[.network].settle(.passed, detail: "Network path available")
        checklist[.pairing].settle(
            .warning,
            detail: "Pairing record is stored; no live session is authenticated.",
            remedy: "Wait for a live device transport.")
        checklist[.tunnel].settle(
            .warning,
            detail: "Local UDP responder and in-process self-test respond; no remote device transport is connected.",
            remedy: "Confirm an authenticated device session separately.")
        checklist[.anisette].settle(.passed, detail: "Anisette endpoint responded.")

        XCTAssertTrue(checklist.isHealthy)
        XCTAssertEqual(checklist.warnings.count, 2)
        XCTAssertFalse(checklist.summary.contains("Everything works"))
        XCTAssertTrue(checklist[.pairing].verdict == .warning)
        XCTAssertTrue(checklist[.tunnel].verdict == .warning)
    }

    func testSummaryCountsFailures() {
        var checklist = ConnectionChecklist()
        checklist[.network].settle(.failed, detail: "No network")
        checklist[.pairing].settle(.failed, detail: "No pairing record")
        XCTAssertTrue(checklist.summary.contains("2 checks failed"))

        checklist.reset()
        XCTAssertEqual(checklist.nextPending, .network)
        XCTAssertTrue(checklist.failures.isEmpty)
    }

    func testTheNextStepIsTheNextKind() {
        XCTAssertEqual(ConnectionCheck.Kind.network.next, .pairing)
        XCTAssertEqual(ConnectionCheck.Kind.pairing.next, .tunnel)
        XCTAssertEqual(ConnectionCheck.Kind.tunnel.next, .anisette)
        XCTAssertNil(ConnectionCheck.Kind.anisette.next)
    }

    // MARK: - Latency ranking

    private let fast = URL(string: "https://fast.example.com")!
    private let slow = URL(string: "https://slow.example.com")!
    private let dead = URL(string: "https://dead.example.com")!

    func testTheFastestHealthyServerWins() {
        let measurements = [
            AnisetteLatencyRanking.Measurement(serverURL: slow, milliseconds: 900),
            AnisetteLatencyRanking.Measurement(serverURL: dead, milliseconds: nil),
            AnisetteLatencyRanking.Measurement(serverURL: fast, milliseconds: 120),
        ]
        XCTAssertEqual(
            AnisetteLatencyRanking.fastest(among: measurements)?.serverURL, fast)
        XCTAssertTrue(
            AnisetteLatencyRanking.shouldSwitch(among: measurements, current: slow))
        XCTAssertFalse(
            AnisetteLatencyRanking.shouldSwitch(among: measurements, current: fast))
    }

    func testAnUnmeasuredServerIsNeverChosen() {
        let measurements = [AnisetteLatencyRanking.Measurement(serverURL: dead, milliseconds: nil)]
        XCTAssertNil(AnisetteLatencyRanking.fastest(among: measurements))
        XCTAssertFalse(
            AnisetteLatencyRanking.shouldSwitch(among: measurements, current: nil))
    }

    func testATieKeepsTheConfiguredServer() {
        let measurements = [
            AnisetteLatencyRanking.Measurement(serverURL: fast, milliseconds: 200),
            AnisetteLatencyRanking.Measurement(serverURL: slow, milliseconds: 200),
        ]
        XCTAssertEqual(
            AnisetteLatencyRanking.fastest(among: measurements, current: slow)?.serverURL, slow)
        XCTAssertFalse(
            AnisetteLatencyRanking.shouldSwitch(among: measurements, current: slow))
    }

    func testDescribingAMeasurement() {
        XCTAssertEqual(
            AnisetteLatencyRanking.describing(.init(serverURL: fast, milliseconds: 412)), "412 ms")
        XCTAssertEqual(
            AnisetteLatencyRanking.describing(.init(serverURL: dead, milliseconds: nil)),
            "No response")
    }
}
