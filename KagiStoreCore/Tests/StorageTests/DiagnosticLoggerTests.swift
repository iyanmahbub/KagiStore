// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class DiagnosticLoggerTests: XCTestCase {
    func testEventsPreserveContextAcrossAllDomains() async throws {
        let fixture = try LoggerFixture(capacity: 32)
        defer { fixture.remove() }
        let domains = DiagnosticDomain.allCases

        for domain in domains {
            await fixture.logger.record(
                domain: domain,
                operation: "test-operation",
                stage: "completed",
                severity: .info,
                engineUsed: "Native",
                humanSummary: "Operation completed.",
                state: ["itemCount": "3"],
                file: "Tests/DiagnosticLoggerTests.swift",
                function: #function,
                line: 14
            )
        }

        let events = await fixture.logger.snapshot()
        XCTAssertEqual(Set(events.map(\.domain)), Set(domains))
        XCTAssertEqual(events.first?.sourceFile, "Tests/DiagnosticLoggerTests.swift")
        XCTAssertEqual(events.first?.sourceLine, 14)
        XCTAssertEqual(events.first?.state["itemCount"], "3")
        XCTAssertTrue(events.first?.timestampText.contains(".") == true)
    }

    func testAsyncStreamBroadcastsSanitizedEvents() async throws {
        let fixture = try LoggerFixture()
        defer { fixture.remove() }
        let stream = await fixture.logger.stream(replayExisting: false)

        await fixture.logger.record(
            domain: .library,
            operation: "signing",
            stage: "signature-applied",
            severity: .info,
            humanSummary: "Signature applied.",
            state: ["token": "secret-token"]
        )

        var iterator = stream.makeAsyncIterator()
        let event = await iterator.next()
        XCTAssertEqual(event?.stage, "signature-applied")
        XCTAssertEqual(event?.state["token"], "[REDACTED]")
        XCTAssertFalse(event?.consoleLine.contains("secret-token") == true)
    }

    func testRingBufferRotationAndRollingFileRotation() async throws {
        let fixture = try LoggerFixture(capacity: 2, rotationLimit: 4_096)
        defer { fixture.remove() }
        for index in 0..<4 {
            await fixture.logger.record(
                domain: .network,
                operation: "fetch",
                stage: "\(index)",
                severity: .warning,
                humanSummary: String(repeating: "safe diagnostic detail ", count: 40)
            )
        }

        let events = await fixture.logger.snapshot()
        XCTAssertEqual(events.map(\.stage), ["2", "3"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.logURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.rotatedURL.path))
    }

    func testActiveLogStaysUnderFiveMiBAndRetainedRotationsUnderTenMiB() async throws {
        let activeLimit = 5 * 1_024 * 1_024
        let retainedLimit = 10 * 1_024 * 1_024
        let fixture = try LoggerFixture(
            capacity: 1,
            rotationLimit: activeLimit,
            retainedBytesLimit: retainedLimit
        )
        defer { fixture.remove() }
        let detail = String(repeating: "bounded diagnostic record ", count: 90_000)
        for index in 0..<7 {
            await fixture.logger.record(
                domain: .network,
                operation: "rotation-boundary",
                stage: "\(index)",
                severity: .info,
                humanSummary: detail
            )
        }

        let activeSize = Int64((try fixture.logURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let rotated = try FileManager.default.contentsOfDirectory(at: fixture.directory, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.lastPathComponent.hasPrefix("activity.jsonl.") }
        let retainedSize = rotated.reduce(Int64.zero) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        XCTAssertLessThanOrEqual(activeSize, Int64(activeLimit))
        XCTAssertLessThanOrEqual(activeSize + retainedSize, Int64(retainedLimit))
        XCTAssertGreaterThanOrEqual(rotated.count, 1)
    }

    func testOversizedSingleEventCannotExceedTheActiveFileLimit() async throws {
        let fixture = try LoggerFixture(capacity: 1, rotationLimit: 1_024)
        defer { fixture.remove() }
        await fixture.logger.record(
            domain: .network,
            operation: "oversized-event",
            stage: "bounded",
            humanSummary: String(repeating: "x", count: 2_000)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.logURL.path))
        let snapshot = await fixture.logger.snapshot()
        XCTAssertEqual(snapshot.count, 1)
    }

    func testRedactorRemovesCredentialsKeysPathsAndQueryValues() {
        let privateKey = "-----BEGIN PRIVATE KEY-----\nprivate-material\n-----END PRIVATE KEY-----"
        let input = "password=hunter2 token:abc123 Authorization: Bearer access-token "
            + "url https://example.test/path?session=private-value user@example.test \(privateKey) "
            + "/Users/tester/secret.p12"
        let safe = DiagnosticRedactor.sanitize(input)

        let secrets = [
            "hunter2", "abc123", "access-token", "private-value", "user@example.test",
            "private-material", "secret.p12"
        ]
        for secret in secrets {
            XCTAssertFalse(safe.contains(secret), "Unexpected secret in sanitized text: \(secret)")
        }
        XCTAssertTrue(safe.contains("[REDACTED PRIVATE KEY]"))
        XCTAssertTrue(safe.contains("[LOCAL PATH]"))
    }

    func testRedactorRemovesAnisetteHeadersAndFullUDIDsButKeepsProfileIdentifiers() {
        let udid = "0123456789ABCDEF0123456789ABCDEF01234567"
        let input = "X-Apple-I-MD: anisette-secret X-Apple-I-MD-M=other-secret "
            + "device=\(udid) profileID=ABCDE12345/com.example.app error=-999"
        let safe = DiagnosticRedactor.sanitize(input)

        XCTAssertFalse(safe.contains("anisette-secret"))
        XCTAssertFalse(safe.contains("other-secret"))
        XCTAssertFalse(safe.contains(udid))
        XCTAssertTrue(safe.contains("ABCDE12345/com.example.app"))
        XCTAssertTrue(safe.contains("error=-999"))
    }

    func testLiveInstallConsolePreferenceDefaultsToOff() throws {
        let suiteName = "diagnostic-preference.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertFalse(DiagnosticPreferences.liveInstallConsoleDefault)
        XCTAssertNil(defaults.object(forKey: DiagnosticPreferences.liveInstallConsoleKey))
        XCTAssertFalse(defaults.bool(forKey: DiagnosticPreferences.liveInstallConsoleKey))
    }
}

private struct LoggerFixture {
    let defaults: UserDefaults
    let suiteName: String
    let directory: URL
    let logger: DiagnosticLogger

    var logURL: URL { directory.appendingPathComponent("activity.jsonl") }
    var rotatedURL: URL { logURL.appendingPathExtension("1") }

    init(
        capacity: Int = 10,
        rotationLimit: Int = 1_048_576,
        retainedBytesLimit: Int = 10 * 1_024 * 1_024
    ) throws {
        let suiteName = "diagnostic-logger.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw CocoaError(.fileReadUnknown)
        }
        self.defaults = defaults
        self.suiteName = suiteName
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("diagnostic-logger-\(UUID().uuidString)", isDirectory: true)
        logger = DiagnosticLogger(
            capacity: capacity,
            defaultsSuiteName: suiteName,
            storageDirectory: directory,
            rotationLimit: rotationLimit,
            retainedBytesLimit: retainedBytesLimit
        )
    }

    func remove() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }
}
