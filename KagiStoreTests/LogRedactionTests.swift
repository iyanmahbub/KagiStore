//
//  LogRedactionTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

/// Log privacy: secret-shaped values never reach the log file. Key–value
/// forms lose their value while the key stays, ordinary lines pass
/// through untouched, and matching is case-insensitive.
///
/// Re-expresses the report-privacy scenarios — seeded secrets must not
/// survive into any log surface — against KagiStore's `LogRedactor`.
/// KagiStore has no problem-report feature, so the harness-level
/// end-to-end report scan from the reference suite is out of scope; see
/// the risk plan's M3 divergence notes.
final class LogRedactionTests: XCTestCase {
    private let redactor = LogRedactor()

    func testKeyedSecretsLoseTheirValues() {
        let samples = [
            "password: hunter2",
            "password=hunter2",
            "token=ghp_abc123",
            "API_KEY: sk-live-9999",
            "api-key=sk-live-9999",
            "private key: PEM-START",
            "passphrase = open-sesame",
            "secret: 42",
        ]
        for sample in samples {
            let redacted = redactor.redact(sample)
            XCTAssertFalse(
                redacted.contains(
                    sample.split(separator: " ").last
                        .map(String.init) ?? sample),
                "value survived in: \(redacted)")
            XCTAssertTrue(
                redacted.contains("<redacted>"),
                "no marker in: \(redacted)")
        }
    }

    func testKeysRemainVisibleSoLinesStayUseful() {
        let redacted = redactor.redact("signing failed: password: old-value")
        XCTAssertTrue(redacted.contains("password"))
        XCTAssertTrue(redacted.hasPrefix("signing failed: password"))
        XCTAssertFalse(redacted.contains("old-value"))
    }

    func testOrdinaryLinesPassThroughUntouched() {
        let lines = [
            "install finished in 3.2s",
            "the password policy is documented in the handbook",
            "tokenized wording without a value",
            "downloaded 42 of 100 bytes",
        ]
        for line in lines {
            XCTAssertEqual(
                redactor.redact(line), line,
                "must not rewrite: \(line)")
        }
    }

    func testMatchingIsCaseInsensitive() {
        let redacted = redactor.redact("TOKEN: ABCDEF")
        XCTAssertFalse(redacted.contains("ABCDEF"))
        XCTAssertTrue(redacted.contains("TOKEN"))
    }

    func testEverySecretOnOneLineIsScrubbed() {
        let redacted = redactor.redact(
            "auth password: one token=two api_key:three")
        XCTAssertFalse(redacted.contains("one"))
        XCTAssertFalse(redacted.contains("two"))
        XCTAssertFalse(redacted.contains("three"))
        XCTAssertEqual(redacted.components(separatedBy: "<redacted>").count - 1, 3)
    }

    func testRedactionIsIdempotent() {
        let once = redactor.redact("password: hunter2")
        XCTAssertEqual(redactor.redact(once), once)
    }
}
