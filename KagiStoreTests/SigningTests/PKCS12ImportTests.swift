//
//  PKCS12ImportTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// PKCS#12 import contract: a modern PBES2/AES container imports, a
/// wrong password is a definitive answer, and malformed or truncated
/// input fails with a typed error instead of crashing.
///
/// Re-expresses the PKCS#12-modern scenarios against KagiStore's
/// `PKCS12Identity.importFrom` (platform import with the local fallback
/// reader). The fixture is a throwaway self-signed certificate exported
/// with OpenSSL 3 defaults — PBES2, PBKDF2, AES-256-CBC, SHA-256 MAC —
/// exactly the format the platform importer may refuse and the fallback
/// reader must handle.
final class PKCS12ImportTests: XCTestCase {
    static let password = "kagistore-fixture"
    private static let commonName = "KagiStore Test Fixture"

    /// `openssl req -x509 … -subj "/CN=KagiStore Test Fixture"` +
    /// `openssl pkcs12 -export -passout pass:kagistore-fixture`
    /// (PBES2 / AES-256-CBC / PBKDF2, MAC sha256).
    static let fixture = Data(
        base64Encoded: """
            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
            """)!

    func testModernFixtureImportsWithItsIdentity() throws {
        let identity = try PKCS12Identity.importFrom(
            Self.fixture, password: Self.password)
        XCTAssertEqual(identity.commonName, Self.commonName)
        XCTAssertEqual(identity.label, Self.commonName)
        XCTAssertFalse(
            identity.isExpired(),
            "the throwaway certificate is minted well into the future")
        XCTAssertFalse(identity.certificateDER.isEmpty)
        XCTAssertFalse(identity.certificateChain.isEmpty)
    }

    func testWrongPasswordIsDefinitive() {
        XCTAssertThrowsError(
            try PKCS12Identity.importFrom(
                Self.fixture, password: "definitely-wrong")
        ) { error in
            XCTAssertEqual(error as? PKCS12Identity.ImportError, .badPassword)
        }
    }

    func testGarbageIsAControlledFailure() {
        XCTAssertThrowsError(
            try PKCS12Identity.importFrom(
                Data("this is not a PKCS#12 container".utf8),
                password: Self.password)
        ) { error in
            guard let error = error as? PKCS12Identity.ImportError else {
                return XCTFail("typed ImportError expected, got \(error)")
            }
            if case .unreadable = error { return }
            if case .badPassword = error {
                return XCTFail("garbage must not read as a wrong password")
            }
            XCTFail("unexpected ImportError \(error)")
        }
    }

    func testTruncationSweepNeverCrashes() {
        let lengths = [
            1, 8, 64, 256, 1_024, 2_048,
            Self.fixture.count / 2, Self.fixture.count - 1,
        ]
        for length in lengths where length < Self.fixture.count {
            let prefix = Self.fixture.prefix(length)
            XCTAssertThrowsError(
                try PKCS12Identity.importFrom(Data(prefix), password: Self.password),
                "prefix of \(length) bytes must fail closed"
            ) { error in
                XCTAssertNotNil(
                    error as? PKCS12Identity.ImportError,
                    "prefix \(length): typed error expected")
            }
        }
    }

    func testEmptyInputIsRefused() {
        XCTAssertThrowsError(
            try PKCS12Identity.importFrom(
                Data(), password: Self.password)
        ) { error in
            XCTAssertNotNil(error as? PKCS12Identity.ImportError)
        }
    }

    func testOversizedArchiveIsRejectedBeforePlatformImport() {
        let oversized = Data(repeating: 0, count: PKCS12Identity.maximumImportSize + 1)
        XCTAssertThrowsError(
            try PKCS12Identity.importFrom(oversized, password: Self.password)
        ) { error in
            XCTAssertEqual(error as? PKCS12Identity.ImportError, .tooLarge)
        }
    }

    func testFileURLConvenienceRejectsOversizedInput() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oversized-\(UUID().uuidString).p12")
        try Data(repeating: 0, count: PKCS12Identity.maximumImportSize + 1).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(
            try PKCS12Identity.importFrom(contentsOf: url, password: Self.password)
        ) { error in
            XCTAssertEqual(error as? PKCS12Identity.ImportError, .tooLarge)
        }
    }

    func testFileURLConvenienceMatchesTheDataPath() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fixture-\(UUID().uuidString).p12")
        try Self.fixture.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let identity = try PKCS12Identity.importFrom(
            contentsOf: url,
            password: Self.password)
        XCTAssertEqual(identity.commonName, Self.commonName)
    }
}
