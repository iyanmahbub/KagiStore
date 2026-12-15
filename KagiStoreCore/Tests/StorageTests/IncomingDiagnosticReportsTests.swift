// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest

final class IncomingDiagnosticReportsTests: XCTestCase {
    func testJITProbeReportParsingAndNetworkRevisionBinding() throws {
        let data = Data("""
        {"kind":"jit-probe","status":"passed","networkRevision":7,
         "timestamp":"2026-04-02T10:11:12Z","bundleIdentifier":"org.example.probe",
         "summary":"Executable memory and rewrite probe succeeded."}
        """.utf8)
        let report = try XCTUnwrap(JITProbeReportParser.parse(data))
        XCTAssertTrue(report.passed)
        XCTAssertEqual(report.networkRevision, 7)
        XCTAssertEqual(report.bundleIdentifier, "org.example.probe")
        XCTAssertEqual(report.summary, "Executable memory and rewrite probe succeeded.")
        XCTAssertNil(JITProbeReportParser.parse(Data("{}".utf8)))
    }

    func testCrashLogParserReadsIPSAndLegacyHeaders() throws {
        let ips = Data("""
        {"bug_type":"309","timestamp":"2026-04-02T10:11:12Z"}
        {"timestamp":"2026-04-02T10:11:12Z","bundleInfo":{"CFBundleIdentifier":"org.example.app"}}
        """.utf8)
        let ipsEntry = try XCTUnwrap(CrashLogParser.parse(data: ips, fileName: "sample.ips"))
        XCTAssertEqual(ipsEntry.bundleIdentifier, "org.example.app")
        XCTAssertEqual(ipsEntry.fileName, "sample.ips")

        let legacy = Data("""
        Process:             Sample [123]
        Date/Time:           2026-04-02 10:11:12 +0000
        Identifier:          org.example.legacy
        """.utf8)
        let legacyEntry = try XCTUnwrap(CrashLogParser.parse(data: legacy, fileName: "legacy.crash"))
        XCTAssertEqual(legacyEntry.bundleIdentifier, "org.example.legacy")
        XCTAssertEqual(legacyEntry.timestamp.timeIntervalSince1970, ipsEntry.timestamp.timeIntervalSince1970, accuracy: 1)
    }

    func testIncomingWatcherReturnsOnlyRecentRegularCrashLogs() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = folder.appendingPathComponent("recent.ips")
        let data = Data("""
        {"timestamp":"2026-04-02T10:11:12Z","bundleInfo":{"CFBundleIdentifier":"org.example.recent"}}
        """.utf8)
        try data.write(to: report)
        let watcher = IncomingCrashLogWatcher(directory: folder, recentWindow: 600)
        let entries = await watcher.recentEntries(now: ISO8601DateFormatter().date(from: "2026-04-02T10:15:00Z")!)
        XCTAssertEqual(entries.map(\.bundleIdentifier), ["org.example.recent"])
    }
}
