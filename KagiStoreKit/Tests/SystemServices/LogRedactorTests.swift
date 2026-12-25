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

    func testRedactsIdentityShapedFreeText() {
        let line = redactor.redact(
            "sign in as bob@example.com via https://relay.example.com/path "
                + "for device 12345678-abcdef0123456789 team V4H6J97B85 "
                + "serial 0123456789abcdef")
        XCTAssertFalse(line.contains("bob@example.com"))
        XCTAssertFalse(line.contains("relay.example.com"))
        XCTAssertFalse(line.contains("12345678-abcdef0123456789"))
        XCTAssertFalse(line.contains("V4H6J97B85"))
        XCTAssertFalse(line.contains("0123456789abcdef"))
        XCTAssertTrue(line.contains("<redacted-email>"))
        XCTAssertTrue(line.contains("<redacted-url>"))
        XCTAssertTrue(line.contains("<redacted-device>"))
        XCTAssertTrue(line.contains("<redacted-team>"))
        XCTAssertTrue(line.contains("<redacted-hex>"))
    }

    func testRedactsUUIDAndLongHexSerial() {
        let uuid = redactor.redact("udid 12345678-1234-1234-1234-123456789012")
        XCTAssertFalse(uuid.contains("12345678-1234-1234-1234-123456789012"))
        XCTAssertTrue(uuid.contains("<redacted-device>"))

        let serial = redactor.redact("serial 0123456789abcdef")
        XCTAssertEqual(serial, "serial <redacted-hex>")
    }

    func testKeepsPlainDiagnosticsAndPublicHosts() {
        XCTAssertEqual(
            redactor.redact("refresh completed in 3s"),
            "refresh completed in 3s")
        XCTAssertEqual(
            redactor.redact("contact support at apple.com"),
            "contact support at apple.com")
    }
}
