//
//  AnisetteHealthTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// What the app can honestly say about the anisette server it was pointed at.
final class AnisetteHealthTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let endpoint = URL(string: "https://anisette.example.net")!

    func testNoServerIsAStateNotAnError() {
        let report = AnisetteHealthReport(serverURL: nil)
        XCTAssertEqual(report.status(now: now), .notConfigured)
        XCTAssertFalse(report.status(now: now).permitsSigning)
    }

    func testARecentSuccessIsHealthy() {
        let report = AnisetteHealthReport(
            serverURL: endpoint, lastSuccessAt: now.addingTimeInterval(-3_600))
        XCTAssertEqual(report.status(now: now), .healthy)
        XCTAssertTrue(report.status(now: now).permitsSigning)
    }

    func testASuccessOlderThanADayIsStale() {
        let report = AnisetteHealthReport(
            serverURL: endpoint,
            lastSuccessAt: now.addingTimeInterval(-AnisetteHealthReport.maximumAge - 60))
        XCTAssertEqual(report.status(now: now), .stale)
        XCTAssertFalse(report.status(now: now).permitsSigning)
    }

    func testARefusalIsReportedAsARefusalNotAsANetworkProblem() {
        let report = AnisetteHealthReport(
            serverURL: endpoint, lastSuccessAt: now, lastFailure: "403 Forbidden")
        XCTAssertEqual(report.status(now: now), .refusing)
    }

    func testAnAttemptThatNeverReachedTheServerIsUnreachable() {
        let report = AnisetteHealthReport(
            serverURL: endpoint, lastSuccessAt: now, lastAttemptReachedServer: false)
        XCTAssertEqual(report.status(now: now), .unreachable)
    }

    func testPlainHTTPIsRefusedExceptOnLoopback() {
        XCTAssertTrue(AnisetteHealthReport.isInsecure(URL(string: "http://192.168.1.20:6969")!))
        XCTAssertTrue(AnisetteHealthReport.isInsecure(URL(string: "ftp://example.net")!))
        XCTAssertFalse(AnisetteHealthReport.isInsecure(URL(string: "http://127.0.0.1:6969")!))
        XCTAssertFalse(AnisetteHealthReport.isInsecure(URL(string: "http://localhost:6969")!))
        XCTAssertFalse(AnisetteHealthReport.isInsecure(URL(string: "https://example.net")!))
        let report = AnisetteHealthReport(
            serverURL: URL(string: "http://192.168.1.20:6969"), lastSuccessAt: now)
        XCTAssertEqual(report.status(now: now), .insecure)
    }

    func testEveryStateCarriesASentenceRatherThanABareLabel() {
        for state in AnisetteHealthStatus.allCases {
            XCTAssertFalse(state.title.isEmpty)
            XCTAssertGreaterThan(state.detail.count, 20, "\(state) needs more than a label")
        }
        let report = AnisetteHealthReport(serverURL: endpoint, lastSuccessAt: now)
        XCTAssertTrue(report.summary(now: now).hasPrefix("Healthy"))
    }

    func testThePublishedPolicyAndTheCodeAgreeOnTheAgeLimit() {
        // `data/anisette.json` states 86400 seconds; a site and an app that
        // disagree about staleness would disagree about the same server.
        XCTAssertEqual(AnisetteHealthReport.maximumAge, 86_400)
    }
}
