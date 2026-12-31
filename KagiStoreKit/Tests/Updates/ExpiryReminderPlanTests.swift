//
//  ExpiryReminderPlanTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

private let origin = Date(timeIntervalSinceReferenceDate: 0)

private func at(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }

private let day: TimeInterval = 24 * 60 * 60

/// A seven-day profile gets a three-day and a one-day warning, once each.
final class ExpiryReminderPlanTests: XCTestCase {
    private func entry(
        _ identifier: String = "com.example.app", name: String = "Example",
        expiresIn seconds: TimeInterval
    ) -> ExpirySnapshot.Entry {
        ExpirySnapshot.Entry(
            bundleIdentifier: identifier, name: name, expiresAt: at(seconds))
    }

    func testASevenDayProfileGetsTwoWarningsSoonestLast() {
        let plan = ExpiryReminderPlan.standard
        let reminders = plan.reminders(for: [entry(expiresIn: 7 * day)], at: origin)
        XCTAssertEqual(reminders.count, 2)
        XCTAssertEqual(reminders[0].leadTime, 3 * day)
        XCTAssertEqual(reminders[0].title, "Example expires in 3 days")
        XCTAssertEqual(reminders[1].title, "Example expires tomorrow")
        XCTAssertEqual(reminders[0].fireAt, at(4 * day))
        XCTAssertEqual(reminders[1].fireAt, at(6 * day))
        XCTAssertLessThan(reminders[0].fireAt, reminders[1].fireAt)
    }

    func testTheLastDayPlanPostsOneWarning() {
        let plan = ExpiryReminderPlan.lastDayOnly
        let reminders = plan.reminders(for: [entry(expiresIn: 7 * day)], at: origin)
        XCTAssertEqual(reminders.map(\.leadTime), [day])
        XCTAssertEqual(ExpiryReminderPlan.off.reminders(for: [entry(expiresIn: day)], at: origin), [])
        XCTAssertFalse(ExpiryReminderPlan.off.isEnabled)
    }

    func testAPassedLeadIsNotScheduled() {
        let reminders = ExpiryReminderPlan.standard.reminders(
            for: [entry(expiresIn: 2 * day)], at: origin)
        XCTAssertEqual(reminders.map(\.leadTime), [day], "the three-day moment has gone")
    }

    func testAnExpiredProfileIsNotAReminder() {
        XCTAssertTrue(
            ExpiryReminderPlan.standard
                .reminders(for: [entry(expiresIn: -60)], at: origin).isEmpty)
    }

    func testTwoRowsForTheSameProfileCollapse() {
        let expiry = 7 * day
        let reminders = ExpiryReminderPlan.lastDayOnly.reminders(
            for: [
                entry(expiresIn: expiry),
                entry(
                    "com.example.app", name: "Copy",
                    expiresIn: expiry),
            ], at: origin)
        XCTAssertEqual(reminders.count, 1)
    }

    func testTheIdentifierIsStableAndCarriesTheExpiryInstant() {
        let plan = ExpiryReminderPlan.standard
        let expiry = at(7 * day)
        let first = plan.identifier(
            bundleIdentifier: "com.example.app", expiresAt: expiry, leadTime: .oneDay)
        let second = plan.identifier(
            bundleIdentifier: "com.example.app", expiresAt: expiry, leadTime: .oneDay)
        XCTAssertEqual(first, second)
        XCTAssertTrue(first.hasPrefix(ExpiryReminderPlan.identifierPrefix))
        XCTAssertNotEqual(
            first,
            plan.identifier(
                bundleIdentifier: "com.example.app", expiresAt: at(8 * day), leadTime: .oneDay))
        XCTAssertNotEqual(
            first,
            plan.identifier(
                bundleIdentifier: "com.example.app", expiresAt: expiry, leadTime: .threeDays))
    }

    func testTheQueueIsCappedInFireOrder() {
        let entries = (0..<40).map { index in
            entry(
                "com.example.app\(index)", name: "App \(index)",
                expiresIn: TimeInterval(index + 2) * day)
        }
        let reminders = ExpiryReminderPlan(leadTimes: [.oneDay], maximumReminders: 10)
            .reminders(for: entries, at: origin)
        XCTAssertEqual(reminders.count, 10)
        XCTAssertEqual(reminders.map(\.fireAt), reminders.map(\.fireAt).sorted())
    }
}

/// The ledger stops a refresh from repeating a banner the user already saw.
final class ExpiryReminderLedgerTests: XCTestCase {
    func testADeliveredReminderIsNotPostedAgain() {
        let plan = ExpiryReminderPlan.lastDayOnly
        let reminder = plan.reminders(
            for: [
                ExpirySnapshot.Entry(
                    bundleIdentifier: "com.example.app", name: "Example", expiresAt: at(7 * day))
            ], at: origin)[0]
        var ledger = ExpiryReminderLedger()
        XCTAssertEqual(ledger.undelivered([reminder]).count, 1)
        ledger.markFired(reminder.id, at: origin)
        XCTAssertTrue(ledger.hasFired(reminder.id))
        XCTAssertTrue(ledger.undelivered([reminder]).isEmpty)
    }

    func testUnrelatedIdentifiersAreIgnored() {
        var ledger = ExpiryReminderLedger()
        ledger.markFired("download.finished", at: origin)
        XCTAssertTrue(ledger.fired.isEmpty)
    }

    func testTheEarliestDeliveryWins() {
        let identifier = "expiry.com.example.app.1.86400"
        var ledger = ExpiryReminderLedger()
        ledger.markFired(identifier, at: at(60))
        ledger.markFired(identifier, at: at(3_600))
        XCTAssertEqual(ledger.fired[identifier], at(60))
    }

    func testPruningDropsOnlyOldRecords() {
        var ledger = ExpiryReminderLedger()
        ledger.markFired("expiry.a.1.86400", at: at(0))
        ledger.markFired("expiry.b.2.86400", at: at(10 * day))
        XCTAssertEqual(ledger.prune(before: at(5 * day)), 1)
        XCTAssertEqual(ledger.fired.keys.sorted(), ["expiry.b.2.86400"])
    }

    func testTheLedgerSurvivesARoundTripOrResetsToEmpty() {
        var ledger = ExpiryReminderLedger()
        ledger.markFired("expiry.a.1.86400", at: at(0))
        let data = try? ledger.encoded()
        XCTAssertEqual(data.flatMap(ExpiryReminderLedger.decoded(from:)), ledger)
        XCTAssertEqual(ExpiryReminderLedger.decoded(from: Data("{".utf8)), ExpiryReminderLedger())
    }
}

/// A `.tipa` is the same archive as a `.ipa`, under another name.
final class PackageExportFormatTests: XCTestCase {
    func testBothExtensionsArePackages() {
        XCTAssertTrue(PackageExportFormat.isPackage(fileName: "Example.ipa"))
        XCTAssertTrue(PackageExportFormat.isPackage(fileName: "Example.TIPA"))
        XCTAssertFalse(PackageExportFormat.isPackage(fileName: "Example.zip"))
        XCTAssertFalse(PackageExportFormat.isPackage(fileName: "loopback.yaml"))
    }

    func testInferenceIgnoresCase() {
        XCTAssertEqual(PackageExportFormat.inferred(fromFileName: "Example.IPA"), .ipa)
        XCTAssertEqual(PackageExportFormat.inferred(fromFileName: "Example.TiPa"), .tipa)
        XCTAssertNil(PackageExportFormat.inferred(fromFileName: "manifest.plist"))
    }

    func testEachFormatDeclaresItsOwnContentType() {
        XCTAssertEqual(PackageExportFormat.ipa.contentTypeIdentifier, "app.kagistore.ipa")
        XCTAssertEqual(PackageExportFormat.tipa.contentTypeIdentifier, "app.kagistore.tipa")
    }

    func testSwitchingTheContainerKeepsTheBaseName() {
        XCTAssertEqual(PackageExportFormat.tipa.apply(to: "Example 1.2.ipa"), "Example 1.2.tipa")
        XCTAssertEqual(PackageExportFormat.ipa.apply(to: "Example 1.2.tipa"), "Example 1.2.ipa")
    }

    func testExportNamesCarryTheChosenExtension() throws {
        let facts = IPASourceFacts(
            bundleIdentifier: "com.example.app", displayName: "Example", version: "1.2")
        let ipa = try IPACustomizationPlan.make(
            customization: .init(displayName: "Renamed"), facts: facts, format: .ipa)
        XCTAssertEqual(ipa.exportFileName, "Renamed 1.2.ipa")
        XCTAssertEqual(ipa.exportFormat, .ipa)

        let tipa = try IPACustomizationPlan.make(
            customization: .init(displayName: "Renamed"), facts: facts, format: .tipa)
        XCTAssertEqual(tipa.exportFileName, "Renamed 1.2.tipa")
        XCTAssertEqual(tipa.exportFormat, .tipa)
        XCTAssertEqual(
            IPACustomizationPlan.exportFileName(appName: "A/B:C", version: "1", format: .tipa),
            "A-B-C 1.tipa")
    }
}
