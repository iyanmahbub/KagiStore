//
//  AppDiagnosticLoggerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// The diagnostic screen is only as trustworthy as this ring: bounded, never
/// duplicated, redacted before storage, and readable again after a relaunch.
final class AppDiagnosticLoggerTests: XCTestCase {
    func testClassificationPutsAnErrorInItsOwnBucketAndItsSubsystem() {
        let record = DiagnosticRecord(
            date: .now, level: .error, category: "portal", message: "resultCode 1100")
        XCTAssertTrue(record.buckets.contains(.errors))
        XCTAssertTrue(record.buckets.contains(.appleIDPortal))
        XCTAssertFalse(record.buckets.contains(.signing))
    }

    func testSubsystemBucketsFollowTheWritersCategory() {
        let cases: [(String, DiagnosticCategory)] = [
            ("signing", .signing),
            ("certificate", .signing),
            ("ocsp", .signing),
            ("portal", .appleIDPortal),
            ("anisette", .appleIDPortal),
            ("imports", .imports),
            ("library", .imports),
            ("network", .network),
            ("download", .network),
            ("install", .installation),
            ("device", .installation),
            ("pairing", .installation),
        ]
        for (category, expected) in cases {
            let record = DiagnosticRecord(
                date: .now, level: .info, category: category, message: "x")
            XCTAssertTrue(
                record.buckets.contains(expected), "\(category) should land in \(expected)")
        }
    }

    func testAllMatchesEverythingAndAHiddenLineStaysHidden() {
        let record = DiagnosticRecord(date: .now, level: .info, category: "signing", message: "x")
        XCTAssertTrue(record.matches(.all))
        XCTAssertTrue(record.matches(.signing))
        XCTAssertFalse(record.matches(.imports))
    }

    func testRingDropsTheOldestLinesAtCapacity() async {
        let logger = AppDiagnosticLogger(capacity: 64)
        for index in 0..<70 {
            await logger.record(.info, "runtime", "line \(index)")
        }
        let snapshot = await logger.snapshot()
        XCTAssertEqual(snapshot.count, 64)
        XCTAssertEqual(snapshot.first?.message, "line 6")
        XCTAssertEqual(snapshot.last?.message, "line 69")
    }

    func testIngestIsIdempotent() async {
        let logger = AppDiagnosticLogger(capacity: 64)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = [
            StoreLog.Entry(date: date, level: .notice, category: "portal", message: "1100"),
            StoreLog.Entry(date: date.addingTimeInterval(1), level: .info, category: "signing", message: "signed"),
        ]
        let first = await logger.ingest(entries)
        let second = await logger.ingest(entries)
        XCTAssertEqual(first, 2)
        XCTAssertEqual(second, 0)
        let count = await logger.snapshot().count
        XCTAssertEqual(count, 2)
    }

    func testExportIsFilterableAndNeverSilentlyEmpty() async {
        let logger = AppDiagnosticLogger(capacity: 64)
        await logger.record(.info, "signing", "signed Mail")
        await logger.record(.error, "imports", "package rejected")
        let all = await logger.exportText()
        XCTAssertTrue(all.contains("signed Mail"))
        XCTAssertTrue(all.contains("package rejected"))
        let imports = await logger.exportText(matching: .imports)
        XCTAssertTrue(imports.contains("package rejected"))
        XCTAssertFalse(imports.contains("signed Mail"))
        let empty = AppDiagnosticLogger(capacity: 64)
        let emptyText = await empty.exportText()
        XCTAssertTrue(emptyText.contains("no matching lines"))
    }

    func testCountsCoverEveryFilter() async {
        let logger = AppDiagnosticLogger(capacity: 64)
        await logger.record(.error, "portal", "refused")
        let counts = await logger.counts()
        XCTAssertEqual(counts[.all], 1)
        XCTAssertEqual(counts[.errors], 1)
        XCTAssertEqual(counts[.appleIDPortal], 1)
        XCTAssertEqual(counts[.imports], 0)
        XCTAssertNotNil(counts[.network])
        XCTAssertEqual(counts[.installation], 0)
    }

    func testSecretsAreRedactedBeforeStorage() async {
        let logger = AppDiagnosticLogger(capacity: 64)
        let record = await logger.record(
            .info, "apple",
            "signed in as person@example.com with token abcdef0123456789 and private-key: PEMDATA")
        XCTAssertFalse(record.message.contains("person@example.com"))
        XCTAssertFalse(record.message.contains("abcdef0123456789"))
        XCTAssertFalse(record.message.contains("PEMDATA"))
    }

    func testIngestRemainsIdempotentForImmediateSinkAndScreenRefresh() async {
        let logger = AppDiagnosticLogger(capacity: 64)
        let date = Date(timeIntervalSince1970: 1_700_000_123)
        let entry = StoreLog.Entry(
            date: date, level: .error, category: "imports", message: "archive rejected")
        let first = await logger.ingest([entry])
        let second = await logger.ingest([entry])
        let snapshot = await logger.snapshot()
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 0)
        XCTAssertEqual(snapshot.first?.message, "archive rejected")
    }

    func testEarlyRecordsDoNotPreventLoadingPreviousLaunchFile() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("diagnostics-early-\\(UUID().uuidString)", isDirectory: true)
        let file = directory.appendingPathComponent("diagnostic-log.jsonl")
        defer { try? FileManager.default.removeItem(at: directory) }

        let previous = AppDiagnosticLogger(capacity: 64, storageURL: file)
        await previous.record(.notice, "portal", "previous launch line")

        let current = AppDiagnosticLogger(capacity: 64)
        await current.record(.info, "runtime", "early in-memory line")
        await current.configure(storageURL: file)

        let messages = Set(await current.snapshot().map(\\.message))
        XCTAssertEqual(messages, Set(["previous launch line", "early in-memory line"]))
    }

    func testRecordAndCategoryLengthsAreBoundedBeforePersistence() async {
        let logger = AppDiagnosticLogger(capacity: 64)
        let record = await logger.record(
            .warning,
            String(repeating: "c", count: 200),
            String(repeating: "m", count: 5_000))
        XCTAssertEqual(record.category.count, 96)
        XCTAssertEqual(record.message.count, 4_096)
    }

    func testLongIngestRemainsIdempotentAfterRecordBounding() async {
        let logger = AppDiagnosticLogger(capacity: 64)
        let entry = StoreLog.Entry(
            date: Date(timeIntervalSince1970: 1_700_000_999),
            level: .warning,
            category: String(repeating: "c", count: 120),
            message: String(repeating: "m", count: 5_000))
        let first = await logger.ingest([entry])
        let second = await logger.ingest([entry])
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 0)
        let records = await logger.snapshot()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].message.count, 4_096)
    }

    func testOversizedPersistedLogIsNotLoadedIntoMemory() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("diagnostics-oversized-\\(UUID().uuidString)", isDirectory: true)
        let file = directory.appendingPathComponent("diagnostic-log.jsonl")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 64 * 1_024 * 1_024 + 1).write(to: file)

        let logger = AppDiagnosticLogger(capacity: 64)
        await logger.configure(storageURL: file)
        let records = await logger.snapshot()
        XCTAssertTrue(records.isEmpty)
    }

    func testRelaunchReadsTheLinesThePreviousLaunchWrote() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("diagnostics-\(UUID().uuidString)", isDirectory: true)
        let file = directory.appendingPathComponent("diagnostic-log.jsonl")
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = AppDiagnosticLogger(capacity: 64, storageURL: file)
        await first.record(.notice, "portal", "session expired")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        let second = AppDiagnosticLogger(capacity: 64)
        await second.configure(storageURL: file)
        let restored = await second.snapshot()
        XCTAssertEqual(restored.map(\.message), ["session expired"])

        await second.clear()
        let third = AppDiagnosticLogger(capacity: 64)
        await third.configure(storageURL: file)
        let afterClear = await third.snapshot()
        XCTAssertTrue(afterClear.isEmpty)
    }
}
