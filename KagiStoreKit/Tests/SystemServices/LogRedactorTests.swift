//
//  LogRedactorTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Secret-shaped key–value pairs lose their values in log lines.
final class LogRedactorTests: XCTestCase {
    private let redactor = LogRedactor()

    func testRedactsPasswordAndTokenValues() {
        let line = redactor.redact(
            "login password: hunter2 for account bob")
        XCTAssertFalse(line.contains("hunter2"))
        XCTAssertTrue(line.contains("password:"))
        XCTAssertTrue(line.contains("<redacted>"))

        let token = redactor.redact("Authorization token=abc123 done")
        XCTAssertFalse(token.contains("abc123"))
        XCTAssertTrue(token.contains("token="))
    }

    func testRedactsCaseInsensitivelyAndKeepsPlainLines() {
        let apiKey = redactor.redact("using API-Key: zz99 now")
        XCTAssertFalse(apiKey.contains("zz99"))
        XCTAssertEqual(
            redactor.redact("refresh completed in 3s"),
            "refresh completed in 3s")
    }
}
