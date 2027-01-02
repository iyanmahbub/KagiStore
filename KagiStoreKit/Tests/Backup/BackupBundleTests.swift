//
//  BackupBundleTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Backup archive round-trips and the local install server's URL helpers.
final class BackupBundleTests: XCTestCase {
    func testRoundTripCarriesSourcesSettingsAndCertificates() throws {
        let sources = Data(#"[{"feedURL":"https://example.com/feed.json"}]"#.utf8)
        let settings = Data(#"{"appearance":"dark"}"#.utf8)
        let contents = BackupBundle.Contents(
            sourcesJSON: sources,
            settingsJSON: settings,
            certificates: [
                BackupBundle.SavedCertificate(
                    label: "Example",
                    p12: Data([0x30, 0x01, 0x02]),
                    password: "secret",
                    profile: Data([0x31, 0x02])),
                BackupBundle.SavedCertificate(
                    label: "Second",
                    p12: Data([0x30, 0x03]),
                    password: "also-secret"),
            ])

        let archive = try BackupBundle.encode(contents)
        let decoded = try BackupBundle.decode(archive)

        XCTAssertEqual(decoded.sourcesJSON, sources)
        XCTAssertEqual(decoded.settingsJSON, settings)
        XCTAssertEqual(decoded.certificates.count, 2)
        XCTAssertEqual(decoded.certificates[0].label, "Example")
        XCTAssertEqual(decoded.certificates[0].password, "secret")
        XCTAssertEqual(decoded.certificates[0].profile, Data([0x31, 0x02]))
        XCTAssertEqual(decoded.certificates[1].label, "Second")
        XCTAssertNil(decoded.certificates[1].profile)
    }

    func testFormatOneCertificateIndexMigratesToCurrentContents() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "manifest.json",
            data: Data(#"{"created":"2026-01-01T00:00:00Z","format":1}"#.utf8))
        try writer.addFile(
            path: "certificates/index.json",
            data: Data(#"{"items":[{"label":"Legacy","password":"p12-pass","hasProfile":true}]}"#.utf8))
        try writer.addFile(path: "certificates/00.p12", data: Data([0x30, 0x01]))
        try writer.addFile(path: "certificates/00.mobileprovision", data: Data([0x31, 0x02]))

        let migrated = try BackupBundle.decode(writer.serialized())
        XCTAssertEqual(migrated.certificates.count, 1)
        XCTAssertEqual(migrated.certificates[0].label, "Legacy")
        XCTAssertEqual(migrated.certificates[0].password, "p12-pass")
        XCTAssertEqual(migrated.certificates[0].p12, Data([0x30, 0x01]))
        XCTAssertEqual(migrated.certificates[0].profile, Data([0x31, 0x02]))
    }

    func testCurrentFormatRejectsCertificatePathTraversal() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "manifest.json",
            data: Data(#"{"created":"2026-01-01T00:00:00Z","format":2}"#.utf8))
        try writer.addFile(
            path: "certificates/index.json",
            data: Data(#"{"items":[{"label":"x","password":"p","packagePath":"../../outside.p12","profilePath":null}]}"#.utf8))
        try writer.addFile(path: "certificates/00.p12", data: Data([0x30]))

        XCTAssertThrowsError(try BackupBundle.decode(writer.serialized())) { error in
            XCTAssertEqual(
                error as? BackupBundle.BackupError,
                .undecodable("unsafe certificate archive path"))
        }
    }

    func testUnexpectedArchiveEntriesAreRejected() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "manifest.json",
            data: Data(#"{\"created\":\"2026-01-01T00:00:00Z\",\"format\":2}"#.utf8))
        try writer.addFile(path: "settings.json", data: Data(#"{\"appearance\":\"dark\"}"#.utf8))
        try writer.addFile(path: "certificates/99.p12", data: Data([0x30, 0x01]))

        XCTAssertThrowsError(try BackupBundle.decode(writer.serialized())) { error in
            XCTAssertEqual(
                error as? BackupBundle.BackupError,
                .unexpectedArchiveEntry("certificates/99.p12"))
        }
    }

    func testCertificateMetadataMustBeBoundedAndNonEmpty() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "manifest.json",
            data: Data(#"{\"created\":\"2026-01-01T00:00:00Z\",\"format\":2}"#.utf8))
        try writer.addFile(
            path: "certificates/index.json",
            data: Data(
                #"{\"items\":[{\"label\":\"\",\"password\":\"p\",\"packagePath\":\"certificates/00.p12\",\"profilePath\":null}]}"#.utf8))
        try writer.addFile(path: "certificates/00.p12", data: Data([0x30, 0x01]))

        XCTAssertThrowsError(try BackupBundle.decode(writer.serialized())) { error in
            XCTAssertEqual(
                error as? BackupBundle.BackupError,
                .undecodable("invalid certificate metadata"))
        }
    }

    func testUnsupportedBackupFormatIsRejectedBeforeRestoreDataIsRead() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "manifest.json",
            data: Data(#"{"created":"2026-01-01T00:00:00Z","format":99}"#.utf8))
        try writer.addFile(path: "settings.json", data: Data(#"{"appearance":"dark"}"#.utf8))

        XCTAssertThrowsError(try BackupBundle.decode(writer.serialized())) { error in
            XCTAssertEqual(
                error as? BackupBundle.BackupError,
                .unsupportedFormat(99))
        }
    }

    func testManifestIsRequiredForVersionedRestore() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "settings.json", data: Data(#"{"appearance":"dark"}"#.utf8))

        XCTAssertThrowsError(try BackupBundle.decode(writer.serialized())) { error in
            XCTAssertEqual(
                error as? BackupBundle.BackupError,
                .missingEntry("manifest.json"))
        }
    }

    func testEmptyBundleIsRejected() {
        let contents = BackupBundle.Contents(
            sourcesJSON: Data(),
            settingsJSON: Data(),
            certificates: [])
        XCTAssertThrowsError(try BackupBundle.encode(contents)) { error in
            XCTAssertEqual(error as? BackupBundle.BackupError, .emptyBundle)
        }
    }

    func testServerURLHelpersCarryTheToken() {
        let token = InstallServer.ServedPackage.newToken()
        XCTAssertEqual(token.count, 32)
        let manifest = InstallServer.manifestURL(token: token)
        let package = InstallServer.packageURL(token: token)
        XCTAssertTrue(manifest?.absoluteString.contains("manifest.plist") == true)
        XCTAssertTrue(package?.absoluteString.contains("app.ipa") == true)
        XCTAssertTrue(manifest?.absoluteString.contains("token=\(token)") == true)
        XCTAssertEqual(manifest?.scheme, "https")
        XCTAssertEqual(package?.host, "127.0.0.1")
    }
}
