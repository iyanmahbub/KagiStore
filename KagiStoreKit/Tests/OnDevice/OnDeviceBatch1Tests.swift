//
//  OnDeviceBatch1Tests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// A client configuration that lies is worse than one that refuses.
final class AnisetteClientConfigTests: XCTestCase {
    func testTheDefaultsAreValid() {
        XCTAssertTrue(AnisetteClientConfig.defaults.isValid)
        XCTAssertTrue(AnisetteClientConfig.defaults.violations.isEmpty)
        XCTAssertEqual(
            AnisetteClientConfig.resetToDefaults(), AnisetteClientConfig.defaults)
    }

    func testEveryFieldIsChecked() {
        let broken = AnisetteClientConfig(
            clientInfo: "",
            userAgent: "",
            deviceIdentifier: "not-hex",
            localUserID: "not-a-uuid",
            serialNumber: "abc",
            routingInfo: "abc",
            language: "englishlanguage",
            timeZone: "Mars/Olympus",
            xcodeVersion: "fifteen")
        let fields = Set(broken.violations.map(\.field))
        XCTAssertEqual(
            fields,
            Set([
                .clientInfo, .userAgent, .deviceIdentifier, .localUserID, .serialNumber,
                .routingInfo, .language, .timeZone, .xcodeVersion,
            ]))
        XCTAssertFalse(broken.isValid)
    }

    func testLanguageTagsAndVersionsFollowTheirShapes() {
        for good in ["en", "en-US", "pt-BR", "zh-Hant"] {
            XCTAssertTrue(AnisetteClientConfig.isLanguageTag(good), good)
        }
        for bad in ["", "e", "english", "en_US", "en-", "en-USA1"] {
            XCTAssertFalse(AnisetteClientConfig.isLanguageTag(bad), bad)
        }
        for good in ["15", "15.4", "15.4.1", "3594"] {
            XCTAssertTrue(AnisetteClientConfig.isVersion(good), good)
        }
        for bad in ["", "15.", ".4", "15.4.1.2", "x"] {
            XCTAssertFalse(AnisetteClientConfig.isVersion(bad), bad)
        }
    }

    func testExportWritesSnakeCaseAndImportAcceptsBoth() throws {
        let json = try AnisetteClientConfig.defaults.exportedJSON()
        let text = String(decoding: json, as: UTF8.self)
        XCTAssertTrue(text.contains("\"client_info\""), text)
        XCTAssertTrue(text.contains("\"xcode_version\""), text)
        XCTAssertEqual(
            try AnisetteClientConfig.imported(from: json), AnisetteClientConfig.defaults)

        let camel = """
            {"clientInfo":"<MacBookPro18,3>","userAgent":"Xcode/15.4","deviceIdentifier":
            "0f1e2d3c4b5a69788796a5b4c3d2e1f0","localUserID":"E7C1B3A4-5D6F-4A8B-9C0D-1E2F3A4B5C6D",
            "serialNumber":"F2LZ9K3QP7","routingInfo":"0a0b0c0d","language":"en",
            "timeZone":"America/Los_Angeles","xcodeVersion":"15.4"}
            """
        let decoded = try AnisetteClientConfig.imported(from: Data(camel.utf8))
        XCTAssertEqual(decoded.userAgent, "Xcode/15.4")
        XCTAssertTrue(decoded.isValid)
    }

    func testAMissingKeyFallsBackToTheDefaultRatherThanEmptyText() throws {
        let partial = Data(#"{"language":"en-GB"}"#.utf8)
        let decoded = try AnisetteClientConfig.imported(from: partial)
        XCTAssertEqual(decoded.language, "en-GB")
        XCTAssertEqual(decoded.userAgent, AnisetteClientConfig.defaults.userAgent)
        XCTAssertTrue(decoded.isValid)
    }

    func testIdentityResetReplacesTheMachineFieldsAndClearsADI() {
        let reset = AnisetteClientConfig.defaults.resetIdentity(
            newDeviceIdentifier: "ffffffffffffffffffffffffffffffff", newSerialNumber: "C02XK3QP7")
        XCTAssertEqual(
            reset.config.deviceIdentifier, "ffffffffffffffffffffffffffffffff")
        XCTAssertEqual(reset.config.serialNumber, "C02XK3QP7")
        XCTAssertEqual(reset.config.localUserID, AnisetteClientConfig.defaults.localUserID)
        XCTAssertTrue(reset.clearsADI)
        XCTAssertTrue(reset.config.isValid)
    }

    func testTheTwoProviderModesHaveDifferentBudgets() {
        XCTAssertTrue(AnisetteProviderMode.remotePool.requiresNetwork)
        XCTAssertFalse(AnisetteProviderMode.onDeviceADI.requiresNetwork)
        XCTAssertEqual(
            AnisetteProviderMode.remotePool.rotationBudget(serverCount: 3).servers, 3)
        XCTAssertEqual(
            AnisetteProviderMode.remotePool.rotationBudget(serverCount: 0).servers, 1)
        XCTAssertEqual(
            AnisetteProviderMode.onDeviceADI.rotationBudget(serverCount: 5).servers, 1,
            "a local generator has no second server to move to")
        XCTAssertEqual(
            AnisetteProviderMode.remotePool.rotationBudget(serverCount: 2).identitiesPerServer,
            AnisetteIdentityRotation.identitiesPerServer)
    }

    func testSwitchingModesAlwaysClearsTheStoredIdentity() {
        XCTAssertNil(AnisetteProviderMode.remotePool.switchRequirement(from: .remotePool))
        let toLocal = AnisetteProviderMode.onDeviceADI.switchRequirement(from: .remotePool)
        XCTAssertEqual(toLocal?.clearsADI, true)
        XCTAssertEqual(toLocal?.requiresLoopbackProxy, true)
        let toRemote = AnisetteProviderMode.remotePool.switchRequirement(from: .onDeviceADI)
        XCTAssertEqual(toRemote?.requiresLoopbackProxy, false)
        for mode in AnisetteProviderMode.allCases {
            XCTAssertFalse(mode.title.isEmpty)
            XCTAssertFalse(mode.summary.isEmpty)
        }
    }
}

/// Ten slots, seven days, and an honest gap when a date is unknown.
final class DeveloperPortalSlotTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func appID(_ identifier: String) -> PortalAppID {
        PortalAppID(
            resourceID: "resource-" + identifier, identifier: identifier, name: identifier,
            platform: "IOS")
    }

    private let day: TimeInterval = 86_400

    func testAFreshAccountHasEverySlot() {
        let report = AppIDSlotBudget.evaluate(
            appIDs: [appID("com.example.one")], ledger: AppIDSlotLedger(), at: now)
        XCTAssertEqual(report.capacity, 10)
        XCTAssertEqual(report.free, 10)
        XCTAssertTrue(report.canCreateAppID)
        XCTAssertNil(report.earliestRelease)
        XCTAssertEqual(report.unrecorded, ["com.example.one"])
        XCTAssertTrue(report.summary.contains("may be low"), report.summary)
    }

    func testASlotIsReleasedSevenDaysAfterItWasTaken() {
        var ledger = AppIDSlotLedger()
        ledger.record(appID("com.example.old"), at: now.addingTimeInterval(-7 * day))
        ledger.record(appID("com.example.new"), at: now.addingTimeInterval(-1 * day))
        let report = AppIDSlotBudget.evaluate(
            appIDs: [appID("com.example.old"), appID("com.example.new")], ledger: ledger, at: now)
        XCTAssertEqual(report.occupied.map(\.identifier), ["com.example.new"])
        XCTAssertEqual(report.free, 9)
        XCTAssertEqual(
            report.earliestRelease, now.addingTimeInterval(-1 * day + 7 * day))
        XCTAssertEqual(report.unrecorded, ["com.example.old"])
    }

    func testTenTakenSlotsRefuseTheNextCreationWithADate() async {
        var ledger = AppIDSlotLedger()
        var identifiers: [PortalAppID] = []
        for index in 0..<10 {
            let created = appID("com.example.\(index)")
            ledger.record(created, at: now.addingTimeInterval(-Double(index) * 3_600))
            identifiers.append(created)
        }
        let report = AppIDSlotBudget.evaluate(appIDs: identifiers, ledger: ledger, at: now)
        XCTAssertEqual(report.free, 0)
        XCTAssertFalse(report.canCreateAppID)
        XCTAssertTrue(report.summary.contains("next frees in"), report.summary)
        XCTAssertEqual(
            report.earliestRelease,
            now.addingTimeInterval(-9 * 3_600 + 7 * day),
            "the oldest slot is the one that frees first")
    }

    func testARegistrationThePortalNoLongerListsDoesNotConsumeASlot() {
        var ledger = AppIDSlotLedger()
        ledger.record(appID("com.example.deleted"), at: now.addingTimeInterval(-day))
        let report = AppIDSlotBudget.evaluate(
            appIDs: [appID("com.example.kept")], ledger: ledger, at: now)
        XCTAssertTrue(report.occupied.isEmpty)
        XCTAssertEqual(report.free, 10)
        XCTAssertEqual(report.unrecorded, ["com.example.kept"])
    }

    func testRecordingAgainKeepsTheEarliestDateAndPruneReleases() {
        var ledger = AppIDSlotLedger()
        let created = appID("com.example.one")
        ledger.record(created, at: now)
        ledger.record(created, at: now.addingTimeInterval(-2 * day))
        XCTAssertEqual(ledger.registrations.count, 1)
        XCTAssertEqual(ledger.registrations[0].createdAt, now.addingTimeInterval(-2 * day))
        ledger.prune(now: now.addingTimeInterval(6 * day))
        XCTAssertEqual(ledger.registrations.count, 1)
        ledger.prune(now: now.addingTimeInterval(8 * day))
        XCTAssertTrue(ledger.registrations.isEmpty)
    }

    func testForgettingADeletedAppIDReleasesItsSlot() {
        var ledger = AppIDSlotLedger()
        ledger.record(appID("com.example.one"), at: now)
        ledger.forget(identifier: "COM.EXAMPLE.ONE")
        XCTAssertTrue(ledger.registrations.isEmpty)
    }

    func testTheCountdownIsReadable() {
        let slot = AppIDSlotReport.Slot(
            identifier: "com.example.one", createdAt: now,
            expiresAt: now.addingTimeInterval(3 * day + 4 * 3_600))
        XCTAssertTrue(slot.remainingDescription(at: now).hasPrefix("3d 4h"))
        XCTAssertEqual(slot.remaining(at: now.addingTimeInterval(30 * day)), 0)
        XCTAssertEqual(
            AppIDSlotReport.Slot.duration(from: now, to: now.addingTimeInterval(90)), "1m")
    }

    func testAppGroupIdentifiersAreValidated() {
        XCTAssertEqual(
            PortalAppGroupIdentifier("group.com.example.shared")?.value,
            "group.com.example.shared")
        XCTAssertEqual(
            PortalAppGroupIdentifier(" GROUP.com.example.shared ")?.value,
            "group.com.example.shared")
        XCTAssertNil(PortalAppGroupIdentifier("com.example.shared"))
        XCTAssertNil(PortalAppGroupIdentifier("group."))
    }
}
