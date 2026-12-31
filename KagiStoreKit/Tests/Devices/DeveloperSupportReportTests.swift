//
//  DeveloperSupportReportTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class DeveloperSupportReportTests: XCTestCase {
    private let device = DeviceDiagnosticsSnapshot(
        hardwareIdentifier: "iPhone17,1",
        processArchitecture: "arm64",
        operatingSystem: "iOS 27.0",
        processorCount: 6,
        physicalMemoryBytes: 8_000_000_000)

    func testReportRedactsSecretsAndEncodesExpectedSchema() throws {
        let report = DeveloperSupportReport(
            device: device,
            appVersion: "1.2 (34)",
            bundleIdentifier: "app.kagistore.ios",
            diagnosticLines: [
                "portal password=hunter2 token: abc123 completed"
            ],
            generatedAt: Date(timeIntervalSince1970: 1_800_000_000))

        XCTAssertEqual(report.schemaVersion, 1)
        XCTAssertEqual(report.device.hardwareModel, "iPhone17,1")
        XCTAssertEqual(report.application.bundleIdentifier, "app.kagistore.ios")
        XCTAssertEqual(report.diagnosticLines.count, 1)
        XCTAssertFalse(report.diagnosticLines[0].contains("hunter2"))
        XCTAssertFalse(report.diagnosticLines[0].contains("abc123"))
        XCTAssertTrue(report.diagnosticLines[0].contains("<redacted>"))

        let data = try report.encodedData()
        XCTAssertLessThanOrEqual(data.count, DeveloperSupportReport.maximumEncodedBytes)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        XCTAssertNotNil(object["device"])
        XCTAssertNotNil(object["application"])
    }

    func testReportKeepsOnlyNewestBoundedDiagnosticLines() {
        let lines = (0..<DeveloperSupportReport.maximumDiagnosticLines + 7)
            .map { "line-\($0)" }
        let report = DeveloperSupportReport(
            device: device,
            appVersion: "1.0",
            bundleIdentifier: "app.kagistore.ios",
            diagnosticLines: lines)

        XCTAssertEqual(report.diagnosticLines.count, 200)
        XCTAssertEqual(report.omittedDiagnosticLineCount, 7)
        XCTAssertEqual(report.diagnosticLines.first, "line-7")
        XCTAssertEqual(report.diagnosticLines.last, "line-206")
    }

    func testReportRemovesControlCharactersAndBoundsLineLength() {
        let line = "start\n" + String(repeating: "x", count: 3_000)
        let report = DeveloperSupportReport(
            device: device,
            appVersion: "1.0",
            bundleIdentifier: "app.kagistore.ios",
            diagnosticLines: [line])

        XCTAssertEqual(report.diagnosticLines.count, 1)
        XCTAssertFalse(report.diagnosticLines[0].contains("\n"))
        XCTAssertEqual(
            report.diagnosticLines[0].count,
            DeveloperSupportReport.maximumDiagnosticLineCharacters)
    }
}
