//
//  PasswordProtectedPKCS12ArchiveTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class PasswordProtectedPKCS12ArchiveTests: XCTestCase {
    func testReprotectsPBESEncryptedArchiveAndPreservesIdentityMaterial() throws {
        let source = try fixture()
        let original = try PKCS12FallbackReader.parse(source, password: "test-pass")

        let protected = try PasswordProtectedPKCS12Archive.reencrypt(
            source,
            oldPassword: "test-pass",
            newPassword: "handoff-secret")
        let reopened = try PKCS12FallbackReader.parse(protected, password: "handoff-secret")

        XCTAssertEqual(reopened.leafCertificate, original.leafCertificate)
        XCTAssertEqual(reopened.privateKeyPKCS1, original.privateKeyPKCS1)
        XCTAssertThrowsError(try PKCS12FallbackReader.parse(protected, password: "test-pass"))
    }

    func testRejectsWrongSourcePasswordAndEmptyNewPassword() throws {
        let source = try fixture()

        XCTAssertThrowsError(
            try PasswordProtectedPKCS12Archive.reencrypt(
                source,
                oldPassword: "wrong-password",
                newPassword: "handoff-secret"))
        XCTAssertThrowsError(
            try PasswordProtectedPKCS12Archive.reencrypt(
                source,
                oldPassword: "test-pass",
                newPassword: ""))
    }

    private func fixture() throws -> Data {
        let url: URL?
        #if SWIFT_PACKAGE
            url = Bundle.module.url(
                forResource: "modern-pbes2",
                withExtension: "p12",
                subdirectory: "Certificates/Fixtures")
        #else
            url = Bundle(for: PasswordProtectedPKCS12ArchiveTests.self)
                .url(forResource: "modern-pbes2", withExtension: "p12")
        #endif
        return try Data(contentsOf: XCTUnwrap(url))
    }
}
