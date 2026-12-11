// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class PKCS12FallbackTests: XCTestCase {
    func testOpenSSLReadsOpenSSL3PBES2AES256PKCS12() throws {
        let data = try fixture(named: "modern-pbes2")
        let extracted = try XCTUnwrap(
            OCSPRevocationChecker.extractCertificatesFromPKCS12UsingOpenSSL(
                data: data,
                password: "test-pass"
            )
        )
        XCTAssertFalse(extracted.leaf.isEmpty)
        XCTAssertNoThrow(try OCSPRevocationChecker.parseCertificate(der: extracted.leaf))
        let integrated = try XCTUnwrap(
            OCSPRevocationChecker.extractCertificatesFromPKCS12(data: data, password: "test-pass")
        )
        XCTAssertEqual(integrated.leaf, extracted.leaf)
    }

    func testOpenSSLReadsEmptyPasswordPKCS12() throws {
        let data = try fixture(named: "empty-password")
        let extracted = try XCTUnwrap(
            OCSPRevocationChecker.extractCertificatesFromPKCS12UsingOpenSSL(data: data, password: "")
        )
        XCTAssertFalse(extracted.leaf.isEmpty)
        XCTAssertNoThrow(try OCSPRevocationChecker.parseCertificate(der: extracted.leaf))
    }

    func testOpenSSLRejectsWrongPKCS12Password() throws {
        let data = try fixture(named: "modern-pbes2")
        XCTAssertNil(
            OCSPRevocationChecker.extractCertificatesFromPKCS12UsingOpenSSL(
                data: data,
                password: "incorrect"
            )
        )
    }

    private func fixture(named name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "p12"))
        return try Data(contentsOf: url)
    }
}
