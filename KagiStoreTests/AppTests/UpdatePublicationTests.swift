//
//  UpdatePublicationTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class UpdatePublicationTests: XCTestCase {
    func testMismatchedUpdateKeepsPreviousRetainedPackageAndDownloadedArchive() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-publication-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let retained = directory.appendingPathComponent("retained.ipa")
        let downloaded = directory.appendingPathComponent("downloaded.ipa")
        try Data("previous retained package".utf8).write(to: retained)
        try makeIPA(bundleIdentifier: "com.example.unexpected", version: "2.0").write(to: downloaded)
        let previousBytes = try Data(contentsOf: retained)

        let entry = LibraryEntry(
            bundleIdentifier: "com.example.expected", name: "Expected",
            versionString: "1.0", origin: .file, packageURL: retained)
        let libraryFile = directory.appendingPathComponent("library.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([entry]).write(to: libraryFile)
        let library = LibraryStore(inspector: IPAInspector(), fileURL: libraryFile)
        library.load()

        let result = await library.importStagedPackage(
            at: downloaded,
            origin: .file,
            replaceExisting: true,
            expectedBundleIdentifier: "com.example.expected",
            expectedVersion: "2.0")

        XCTAssertNil(result)
        XCTAssertEqual(library.entries.count, 1)
        XCTAssertEqual(library.entries[0].bundleIdentifier, "com.example.expected")
        XCTAssertEqual(library.entries[0].versionString, "1.0")
        XCTAssertEqual(library.entries[0].packageURL, retained)
        XCTAssertEqual(try Data(contentsOf: retained), previousBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloaded.path))
        XCTAssertTrue(library.importError?.contains("does not match") == true)

        let incompleteMetadataPackage = directory.appendingPathComponent("incomplete.ipa")
        let incompletePackageData = try makeIPA(
            bundleIdentifier: "com.example.expected", version: "2.0")
        try incompletePackageData.write(to: incompleteMetadataPackage)
        let incompleteResult = await library.importStagedPackage(
            at: incompleteMetadataPackage,
            origin: .file,
            expectedBundleIdentifier: "com.example.expected")
        XCTAssertNil(incompleteResult)
        XCTAssertTrue(FileManager.default.fileExists(atPath: incompleteMetadataPackage.path))
        XCTAssertEqual(library.entries[0].packageURL, retained)
    }

    private func makeIPA(bundleIdentifier: String, version: String) throws -> Data {
        var writer = ZipArchiveWriter()
        let plist = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": bundleIdentifier,
                "CFBundleShortVersionString": version,
                "CFBundleVersion": "1",
                "CFBundleExecutable": "Demo",
                "CFBundleName": "Demo",
            ], format: .xml, options: 0)
        try writer.addFile(path: "Payload/Demo.app/Info.plist", data: plist)
        try writer.addFile(path: "Payload/Demo.app/Demo", data: Data("binary".utf8))
        return try writer.serialized()
    }
}
