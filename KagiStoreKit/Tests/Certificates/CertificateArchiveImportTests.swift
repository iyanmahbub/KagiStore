//
//  CertificateArchiveImportTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class CertificateArchiveImportTests: XCTestCase {
    func testOnlyNamedSidecarsCanSupplyAnIdentityPassword() throws {
        let root = try makeTemporaryDirectory()
        let passwordFile = root.appendingPathComponent("password.txt")
        let notes = root.appendingPathComponent("notes.txt")
        try Data("  P12 Password: `secret-123`\n".utf8).write(to: passwordFile)
        try Data("password: do-not-use-this".utf8).write(to: notes)

        XCTAssertEqual(
            CertificateArchivePasswordDiscovery.discover(in: [notes, passwordFile]),
            "secret-123")
        XCTAssertNil(CertificateArchivePasswordDiscovery.discover(in: [notes]))
    }

    func testCertificateArchiveExtractsPairAndIgnoresMetadata() async throws {
        let root = try makeTemporaryDirectory()
        let archiveURL = root.appendingPathComponent("credentials.zip")
        let extractionURL = root.appendingPathComponent("extracted", isDirectory: true)
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Certificates/identity.p12", data: Data("identity".utf8))
        try writer.addFile(path: "Certificates/profile.mobileprovision", data: Data("profile".utf8))
        try writer.addFile(path: "password.txt", data: Data("bundle-secret".utf8))
        try writer.addFile(path: "__MACOSX/fake.p12", data: Data("metadata".utf8))
        try writer.addFile(path: ".DS_Store", data: Data("metadata".utf8))
        try writer.serialized().write(to: archiveURL)

        let extracted = try await extractCertificateFiles(from: archiveURL, into: extractionURL)

        XCTAssertEqual(extracted.p12.map(\.lastPathComponent), ["identity.p12"])
        XCTAssertEqual(extracted.profiles.map(\.lastPathComponent), ["profile.mobileprovision"])
        XCTAssertEqual(extracted.discoveredPassword, "bundle-secret")
        XCTAssertEqual(
            try Data(contentsOf: try XCTUnwrap(extracted.p12.first)),
            Data("identity".utf8))
    }

    func testCertificateArchiveExtractionRejectsDeclaredExpansionOverLimit() async throws {
        let root = try makeTemporaryDirectory()
        let archiveURL = root.appendingPathComponent("oversized.zip")
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "large.bin", data: Data(repeating: 0x41, count: 4096))
        try writer.serialized().write(to: archiveURL)

        let extractionURL = root.appendingPathComponent("extracted", isDirectory: true)
        do {
            _ = try await extractCertificateFiles(
                from: archiveURL,
                into: extractionURL,
                maximumUncompressedBytes: 1024)
            XCTFail("The declared total expansion must be rejected.")
        } catch let error as SecurityScopedFileCopier.CopyError {
            XCTAssertEqual(error, .exceedsMaximumSize)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: extractionURL.path))
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "CertificateArchiveTest-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }
}
