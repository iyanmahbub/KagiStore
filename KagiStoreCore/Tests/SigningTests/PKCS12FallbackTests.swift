// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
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

    func testPasswordProtectedHandoffReencryptsAndRoundTripsModernArchive() throws {
        let source = try fixture(named: "modern-pbes2")
        let exported = try PasswordProtectedPKCS12Archive.reencrypt(
            source,
            oldPassword: "test-pass",
            newPassword: "handoff-secret"
        )
        let identity = try XCTUnwrap(
            OCSPRevocationChecker.extractCertificatesFromPKCS12(data: exported, password: "handoff-secret")
        )
        XCTAssertNoThrow(try OCSPRevocationChecker.parseCertificate(der: identity.leaf))
        XCTAssertNil(
            OCSPRevocationChecker.extractCertificatesFromPKCS12(data: exported, password: "test-pass")
        )
    }

    func testOpenSSLReadsLegacy3DESAndRC2PKCS12() throws {
        for name in ["legacy-3des", "legacy-rc2"] {
            let extracted = try XCTUnwrap(
                OCSPRevocationChecker.extractCertificatesFromPKCS12UsingOpenSSL(
                    data: fixture(named: name),
                    password: "legacy-pass"
                )
            )
            XCTAssertNoThrow(try OCSPRevocationChecker.parseCertificate(der: extracted.leaf))
            let integrated = try XCTUnwrap(
                OCSPRevocationChecker.extractCertificatesFromPKCS12(
                    data: fixture(named: name),
                    password: "legacy-pass"
                )
            )
            XCTAssertEqual(integrated.leaf, extracted.leaf)
        }
    }

    func testCertificateZIPUnpacksPasswordProtectedIdentityAndMatchesProfile() throws {
        let p12Data = try fixture(named: "modern-pbes2")
        let identity = try XCTUnwrap(
            OCSPRevocationChecker.extractCertificatesFromPKCS12(data: p12Data, password: "test-pass")
        )
        let profileData = try profileData(authorizing: identity.leaf)
        let archive = try ZipArchiveService.writeEntries([
            ZipArchiveService.Entry(path: "certs/identity.p12", data: p12Data),
            ZipArchiveService.Entry(path: "certs/profile.mobileprovision", data: profileData),
            ZipArchiveService.Entry(path: "password.txt", data: Data("test-pass\n".utf8))
        ])
        let root = try temporaryDirectory()
        try ZipArchiveService.extractArchive(data: archive, to: root)
        let unpacked = try Data(contentsOf: root.appendingPathComponent("certs/identity.p12"))
        let profile = try Data(contentsOf: root.appendingPathComponent("certs/profile.mobileprovision"))
        let extracted = try XCTUnwrap(
            OCSPRevocationChecker.extractCertificatesFromPKCS12(data: unpacked, password: "test-pass")
        )
        let profilePlist = try MobileProvisionParser.propertyList(from: profile)
        XCTAssertTrue(MobileProvisionParser.authorizesDeveloperCertificate(extracted.leaf, in: profilePlist))
        XCTAssertFalse(MobileProvisionParser.authorizesDeveloperCertificate(Data([0x01]), in: profilePlist))
    }

    func testEmptyPasswordPKCS12MatchesMobileProvision() throws {
        let p12Data = try fixture(named: "empty-password")
        let identity = try XCTUnwrap(
            OCSPRevocationChecker.extractCertificatesFromPKCS12(data: p12Data, password: "")
        )
        let profile = try MobileProvisionParser.propertyList(from: profileData(authorizing: identity.leaf))
        XCTAssertTrue(MobileProvisionParser.authorizesDeveloperCertificate(identity.leaf, in: profile))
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

    private func profileData(authorizing certificate: Data) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: ["DeveloperCertificates": [certificate], "TeamIdentifier": ["TESTTEAM"]],
            format: .xml,
            options: 0
        )
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiCredentialBundle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let directoryPath = directory.path
        addTeardownBlock { [directoryPath] in
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: directoryPath))
        }
        return directory
    }

    private func fixture(named name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "p12"))
        return try Data(contentsOf: url)
    }
}
