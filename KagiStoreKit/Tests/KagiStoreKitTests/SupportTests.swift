import XCTest
@testable import KagiStoreKit

final class SupportTests: XCTestCase {
    // MARK: - SHA-256 (FIPS 180-4 vectors)

    func testSHA256KnownVectors() {
        let vectors: [(String, String)] = [
            ("",
             "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
            ("abc",
             "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
            ("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
             "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
        ]
        for (input, expected) in vectors {
            let digest = SHA256.hash(Data(input.utf8)).hexEncoded
            XCTAssertEqual(digest, expected, "vector for '\(input.prefix(20))'")
        }
    }

    func testSHA256StreamingMatchesOneShot() {
        let data = Data((0..<1_000).map { UInt8($0 % 251) })
        var hasher = SHA256()
        for chunk in data.chunked(into: 137) {
            hasher.update(data: chunk)
        }
        XCTAssertEqual(hasher.finalize().hexEncoded,
                       SHA256.hash(data).hexEncoded)
    }

    // MARK: - Versions

    func testVersionParsingAndOrdering() {
        let cases: [(String, [Int], Bool)] = [
            ("1.2.3", [1, 2, 3], true),
            ("2.0", [2, 0], true),
            ("1.2.3-beta", [1, 2, 3], false),
            ("10.0.1", [10, 0, 1], true),
            ("v1.2", [1, 2], true),
            ("", [], false),
            ("abc", [], false),
        ]
        for (text, components, parses) in cases {
            let version = VersionNumber(text)
            if parses {
                XCTAssertEqual(version.components, components, text)
            } else {
                XCTAssertTrue(version.components.isEmpty, "\(text) should not parse")
            }
        }
        XCTAssertGreaterThan(VersionNumber("1.10.0").components,
                             VersionNumber("1.9.9").components)
        XCTAssertEqual(VersionNumber("1.2.3").displayString, "1.2.3")
    }

    // MARK: - Expiry

    func testExpiryHealthWindows() {
        let now = Date()
        XCTAssertEqual(ExpiryCalculator.health(for: now.addingTimeInterval(30 * 86_400)),
                       .valid)
        XCTAssertEqual(ExpiryCalculator.health(for: now.addingTimeInterval(5 * 86_400)),
                       .expiringSoon)
        XCTAssertEqual(ExpiryCalculator.health(for: now.addingTimeInterval(60 * 60)),
                       .expiringSoon)
        XCTAssertEqual(ExpiryCalculator.health(for: now.addingTimeInterval(-60)),
                       .expired)
        XCTAssertEqual(ExpiryCalculator.health(for: now),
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

private extension Array {
    func chunked(into size: Int) -> [Array<Element>] {
        stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
