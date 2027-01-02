//
//  BackupBundleExportValidationTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class BackupBundleExportValidationTests: XCTestCase {
    private func certificate(
        label: String = "Example",
        password: String = "secret",
        p12: Data = Data([0x30, 0x01]),
        profile: Data? = nil
    ) -> BackupBundle.SavedCertificate {
        BackupBundle.SavedCertificate(
            label: label, p12: p12, password: password, profile: profile)
    }

    func testExportRejectsCertificateMetadataThatRestoreWouldReject() {
        let oversizedLabel = String(repeating: "x", count: 513)
        let oversizedPassword = String(repeating: "p", count: 4_097)
        for item in [
            certificate(label: ""),
            certificate(label: oversizedLabel),
            certificate(password: oversizedPassword),
        ] {
            let contents = BackupBundle.Contents(
                sourcesJSON: Data(), settingsJSON: Data(), certificates: [item])
            XCTAssertThrowsError(try BackupBundle.encode(contents))
        }
    }

    func testExportRejectsEmptyIdentityOrProfilePayload() {
        let emptyIdentity = BackupBundle.Contents(
            sourcesJSON: Data(), settingsJSON: Data(),
            certificates: [certificate(p12: Data())])
        XCTAssertThrowsError(try BackupBundle.encode(emptyIdentity))

        let emptyProfile = BackupBundle.Contents(
            sourcesJSON: Data(), settingsJSON: Data(),
            certificates: [certificate(profile: Data())])
        XCTAssertThrowsError(try BackupBundle.encode(emptyProfile))
    }

    func testExportRejectsCertificateCountBeyondRestoreLimit() {
        let certificates = (0..<65).map {
            certificate(label: "Identity \\($0)")
        }
        let contents = BackupBundle.Contents(
            sourcesJSON: Data(), settingsJSON: Data(), certificates: certificates)
        XCTAssertThrowsError(try BackupBundle.encode(contents)) { error in
            XCTAssertEqual(error as? BackupBundle.BackupError, .archiveLimitExceeded)
        }
    }

    func testExportRejectsArchiveEntryCountBeyondRestoreLimit() {
        // 63 identities with profiles plus the manifest, index, sources and
        // settings require 130 ZIP entries; the decoder permits at most 128.
        let certificates = (0..<63).map {
            certificate(label: "Identity \\($0)", profile: Data([0x31]))
        }
        let contents = BackupBundle.Contents(
            sourcesJSON: Data([0x01]),
            settingsJSON: Data([0x02]),
            certificates: certificates)
        XCTAssertThrowsError(try BackupBundle.encode(contents)) { error in
            XCTAssertEqual(error as? BackupBundle.BackupError, .archiveLimitExceeded)
        }
    }

    func testExportRejectsExpandedPayloadBeyondRestoreLimit() {
        let contents = BackupBundle.Contents(
            sourcesJSON: Data(repeating: 0, count: 64 * 1_048_576 + 1),
            settingsJSON: Data(), certificates: [])
        XCTAssertThrowsError(try BackupBundle.encode(contents)) { error in
            XCTAssertEqual(error as? BackupBundle.BackupError, .archiveLimitExceeded)
        }
    }

    func testValidExportRemainsDecodable() throws {
        let contents = BackupBundle.Contents(
            sourcesJSON: Data(#"{"sources":[]}"#.utf8),
            settingsJSON: Data(#"{"theme":"dark"}"#.utf8),
            certificates: [certificate(profile: Data([0x31, 0x02]))])
        let decoded = try BackupBundle.decode(BackupBundle.encode(contents))
        XCTAssertEqual(decoded.sourcesJSON, contents.sourcesJSON)
        XCTAssertEqual(decoded.settingsJSON, contents.settingsJSON)
        XCTAssertEqual(decoded.certificates.count, 1)
        XCTAssertEqual(decoded.certificates[0].profile, Data([0x31, 0x02]))
    }
}
