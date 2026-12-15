// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreMachO
import KagiStoreNetwork
import KagiFoundation
import Signing
import Storage
import XCTest

final class ExternalGuestStorefrontAccountDiagnosticsTests: XCTestCase {
    func testGuestFolderScanIsReadOnlyAndNeverQueueEligible() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let bundle = root.appendingPathComponent("ReadOnly.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let metadata: [String: Any] = [
            "CFBundleDisplayName": "Read Only Guest",
            "CFBundleIdentifier": "org.example.readonly",
            "CFBundleShortVersionString": "1.2",
            "CFBundleVersion": "12"
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
        try plist.write(to: bundle.appendingPathComponent("Info.plist"))

        let scan = GuestApplicationsScanner.scan(folderURL: root)
        let app = try XCTUnwrap(scan.applications.first)
        XCTAssertEqual(app.displayName, "Read Only Guest")
        XCTAssertEqual(app.bundleIdentifier, "org.example.readonly")
        XCTAssertEqual(app.marketingVersion, "1.2")
        XCTAssertEqual(app.buildNumber, "12")
        XCTAssertFalse(app.isEligibleForMainSigningQueue)
        XCTAssertFalse(app.isEligibleForMainInstallationQueue)
        XCTAssertEqual(try Data(contentsOf: bundle.appendingPathComponent("Info.plist")), plist)
    }

    func testStorefrontAndExplicitVersionIDRequests() throws {
        let storefront = try AppStoreStorefront(countryCode: "jp")
        let link = try XCTUnwrap(URL(string: "https://apps.apple.com/jp/app/thing/id345678901"))
        let lookup = try AppStoreRequestBuilder.lookupURL(for: .storeLink(link), storefront: storefront)
        let query = URLComponents(url: lookup, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first(where: { $0.name == "country" })?.value, "jp")
        XCTAssertEqual(query?.first(where: { $0.name == "id" })?.value, "345678901")

        let endpoint = try XCTUnwrap(URL(string: "https://versions.example.test/history"))
        let request = try AppStoreRequestBuilder.versionHistoryRequest(
            endpoint: endpoint,
            appID: "345678901",
            storefront: storefront,
            versionID: "version-key-22"
        )
        XCTAssertEqual(
            URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "versionId" })?.value,
            "version-key-22"
        )
        let versions = [
            AppStoreHistoricalVersion(versionID: "version-key-21", version: "2.1", releaseDate: nil, downloadURL: nil),
            AppStoreHistoricalVersion(versionID: "version-key-22", version: "2.2", releaseDate: nil, downloadURL: nil)
        ]
        XCTAssertEqual(try AppStoreVersionHistoryCoordinator.selectVersion(id: "version-key-22", from: versions).version, "2.2")
    }

    func testTeamFailuresStayScopedAndDoNotStopBatch() async throws {
        let items = [
            AppleIDTeamWorkItem(accountID: UUID(), teamIdentifier: "team-a"),
            AppleIDTeamWorkItem(accountID: UUID(), teamIdentifier: "team-b")
        ]
        let results = await AppleIDTeamBatchCoordinator.perform(teams: items, teamIdentifier: \.teamIdentifier) { item in
            if item.teamIdentifier == "TEAM-A" {
                throw AppleIDAuthenticationError(httpStatusCode: 503, grandSlamCode: nil, reason: "unavailable")
            }
            return item.teamIdentifier
        }
        XCTAssertEqual(results.count, 2)
        guard case .failed(let failure) = results[0] else { return XCTFail("Expected team-specific failure") }
        XCTAssertEqual(failure.teamIdentifier, "TEAM-A")
        XCTAssertEqual(failure.category, .serviceUnavailable)
        guard case .succeeded(let team, _) = results[1] else { return XCTFail("Healthy team was not refreshed") }
        XCTAssertEqual(team, "TEAM-B")
    }

    func testJITProbeAndCrashReportParsingAreLocalAndDeterministic() throws {
        let probe = Data("""
        {"kind":"jit-probe","status":"passed","networkRevision":3,
         "timestamp":"2026-04-02T10:11:12Z","bundleIdentifier":"org.example.probe","summary":"Probe passed."}
        """.utf8)
        let parsedProbe = try XCTUnwrap(JITProbeReportParser.parse(probe))
        XCTAssertTrue(parsedProbe.passed)
        XCTAssertEqual(parsedProbe.networkRevision, 3)

        let crash = Data("""
        {"timestamp":"2026-04-02T10:11:12Z","bundleInfo":{"CFBundleIdentifier":"org.example.crashed"}}
        """.utf8)
        let parsedCrash = try XCTUnwrap(CrashLogParser.parse(data: crash, fileName: "local.ips"))
        XCTAssertEqual(parsedCrash.bundleIdentifier, "org.example.crashed")
        XCTAssertEqual(parsedCrash.fileName, "local.ips")
    }
}
