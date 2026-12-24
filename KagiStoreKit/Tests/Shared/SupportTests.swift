//
//  SupportTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class SupportTests: XCTestCase {
    // MARK: - SHA-256 (FIPS 180-4 vectors)

    func testSHA256KnownVectors() {
        let vectors: [(String, String)] = [
            (
                "",
                "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
            ),
            (
                "abc",
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            ),
            (
                "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
                "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
            ),
        ]
        for (input, expected) in vectors {
            let digest = SHA256.hash(Data(input.utf8)).hexEncodedString
            XCTAssertEqual(digest, expected, "vector for '\(input.prefix(20))'")
        }
    }

    func testSHA256StreamingMatchesOneShot() {
        let data = Data((0..<1_000).map { UInt8($0 % 251) })
        var hasher = SHA256()
        for chunk in data.chunked(into: 137) {
            hasher.process(chunk)
        }
        XCTAssertEqual(
            hasher.finalize().hexEncodedString,
            SHA256.hash(data).hexEncodedString)
    }

    // MARK: - Versions

    func testVersionParsingAndOrdering() {
        XCTAssertEqual(VersionNumber("1.2.3").description, "1.2.3")
        XCTAssertEqual(VersionNumber("  2.0  ").rawValue, "  2.0  ", "original spelling is preserved")
        XCTAssertEqual(VersionNumber("v1.2").rawValue, "v1.2")
        XCTAssertEqual(VersionNumber("").rawValue, "", "empty versions stay empty")

        // Numeric component comparison with implicit zero padding.
        XCTAssertLessThan(VersionNumber("1.9.9"), VersionNumber("1.10.0"))
        XCTAssertLessThan(VersionNumber("2.0"), VersionNumber("2.0.1"))
        XCTAssertLessThan(VersionNumber("1.0"), VersionNumber("1.0.1"))
        XCTAssertFalse(VersionNumber("1.0") < VersionNumber("1.0"))

        // Pre-release sorts before the release of the same core.
        XCTAssertTrue(VersionNumber("1.2.3-beta").isPreRelease)
        XCTAssertFalse(VersionNumber("1.2.3").isPreRelease)
        XCTAssertLessThan(VersionNumber("1.2.3-beta"), VersionNumber("1.2.3"))
        XCTAssertLessThan(VersionNumber("1.2.3-beta.2"), VersionNumber("1.2.3-beta.10"))

        // Equality is raw-value equality.
        XCTAssertEqual(VersionNumber("1.2.3"), VersionNumber("1.2.3"))
        XCTAssertNotEqual(VersionNumber("1.2.3"), VersionNumber("1.2.4"))
    }

    // MARK: - Expiry

    func testExpiryHealthWindows() {
        let now = Date()
        XCTAssertEqual(
            ExpiryCalculator.health(for: now.addingTimeInterval(30 * 86_400)),
            .valid)
        XCTAssertEqual(
            ExpiryCalculator.health(for: now.addingTimeInterval(5 * 86_400)),
            .expiringSoon)
        XCTAssertEqual(
            ExpiryCalculator.health(for: now.addingTimeInterval(60 * 60)),
            .expiringSoon)
        XCTAssertEqual(
            ExpiryCalculator.health(for: now.addingTimeInterval(-60)),
            .expired)
        XCTAssertEqual(
            ExpiryCalculator.health(for: now),
            .expiringSoon,
            "expiring exactly now counts as expiring soon")
    }

    func testDaysRemaining() {
        let now = Date()
        XCTAssertEqual(ExpiryCalculator.daysRemaining(until: now), 0)
        XCTAssertEqual(ExpiryCalculator.daysRemaining(until: now.addingTimeInterval(86_400 * 3 + 3_600)), 3)
        XCTAssertEqual(ExpiryCalculator.daysRemaining(until: now.addingTimeInterval(-86_400)), -1)
    }

    // MARK: - Logging

    func testLogRedaction() {
        let redacted = StoreLog.redact("password=hunter2 token: abc123 secret topsecret")
        XCTAssertFalse(redacted.contains("hunter2"))
        XCTAssertFalse(redacted.contains("abc123"))
        XCTAssertTrue(redacted.contains("•"))
        XCTAssertEqual(StoreLog.redact("plain text stays"), "plain text stays")
        XCTAssertEqual(StoreLog.maskedEmail("user@example.com"), "u••@example.com")
        XCTAssertEqual(StoreLog.maskedEmail("ab@x.io"), "a•@x.io")
    }
}

private extension Data {
    func chunked(into size: Int) -> [Data] {
        stride(from: 0, to: count, by: size).map {
            self[$0..<Swift.min($0 + size, count)]
        }
    }
}
