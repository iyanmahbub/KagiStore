// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import XCTest
@testable import KagiStore

final class CertificateArchivePasswordDiscoveryTests: XCTestCase {
    func testFindsP12PasswordFromNamedSidecar() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let passwordFile = directory.appendingPathComponent("password.txt")
        try Data("  P12 Password: `secret-123`\n".utf8).write(to: passwordFile)
        let unrelated = directory.appendingPathComponent("notes.txt")
        try Data("password: do-not-use-this".utf8).write(to: unrelated)

        XCTAssertEqual(CertificateArchivePasswordDiscovery.discover(in: [unrelated, passwordFile]), "secret-123")
    }

    func testFindsBarePasswordInLegacyCertSidecar() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let passwordFile = directory.appendingPathComponent("cert.txt")
        try Data(" legacy-secret \n".utf8).write(to: passwordFile)

        XCTAssertEqual(CertificateArchivePasswordDiscovery.discover(in: [passwordFile]), "legacy-secret")
    }

    func testZIPCertificatePackExtractsPairAndIgnoresMacOSMetadata() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiCertificatePackTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archiveURL = root.appendingPathComponent("credentials.zip")
        let extractionURL = root.appendingPathComponent("extracted", isDirectory: true)
        let archive = try ZipArchiveService.writeEntries([
            ZipArchiveService.Entry(path: "Certificates/identity.p12", data: Data("identity".utf8)),
            ZipArchiveService.Entry(
                path: "Certificates/profile.mobileprovision",
                data: Data("profile".utf8)
            ),
            ZipArchiveService.Entry(path: "password.txt", data: Data("bundle-secret".utf8)),
            ZipArchiveService.Entry(path: "__MACOSX/fake.p12", data: Data("metadata".utf8)),
            ZipArchiveService.Entry(path: ".DS_Store", data: Data("metadata".utf8))
        ])
        try archive.write(to: archiveURL)

        let files = try await extractCertificateFiles(from: archiveURL, into: extractionURL)
        XCTAssertEqual(files.p12.map(\.lastPathComponent), ["identity.p12"])
        XCTAssertEqual(files.profiles.map(\.lastPathComponent), ["profile.mobileprovision"])
        XCTAssertEqual(files.discoveredPassword, "bundle-secret")
    }

    func testDoesNotTreatUnrelatedTextAsPassword() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let notes = directory.appendingPathComponent("notes.txt")
        try Data("password: ordinary text".utf8).write(to: notes)

        XCTAssertNil(CertificateArchivePasswordDiscovery.discover(in: [notes]))
    }
}
