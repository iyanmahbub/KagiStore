//
//  HouseArrestArchiveTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class HouseArrestArchiveTests: XCTestCase {
    private struct Manifest: Encodable {
        let schemaVersion: Int
        let bundleIdentifier: String
        let access: AppDataAccess
        let createdAt: Date
        let includedPaths: [String]
    }

    func testAFCReadAndFileInfoOperationsUseExpectedProtocolCodes() {
        XCTAssertEqual(AFCPacketOperation.readDirectory.rawValue, 0x0000_0003)
        XCTAssertEqual(AFCPacketOperation.getFileInfo.rawValue, 0x0000_000A)
        XCTAssertEqual(AFCPacketOperation.fileRead.rawValue, 0x0000_000F)
        XCTAssertEqual(AFCPacketOperation.fileWrite.rawValue, 0x0000_0010)
        XCTAssertEqual(AFCPacketOperation.renamePath.rawValue, 0x0000_0018)
    }

    func testValidDocumentsArchiveIsBoundToExactBundle() throws {
        let archive = try makeArchive(
            bundleIdentifier: "com.example.reader",
            access: .documents,
            paths: ["Documents/notes.txt"])
        defer { try? FileManager.default.removeItem(at: archive) }

        let result = try RemoteServiceDiscoveryHouseArrestClient.validateArchive(
            bundleIdentifier: "com.example.reader", archiveURL: archive)
        XCTAssertEqual(result.access, .documents)
        XCTAssertEqual(result.paths, ["Documents/notes.txt"])
    }

    func testArchiveForAnotherBundleIsRejected() throws {
        let archive = try makeArchive(
            bundleIdentifier: "com.example.reader",
            access: .documents,
            paths: ["Documents/notes.txt"])
        defer { try? FileManager.default.removeItem(at: archive) }

        XCTAssertThrowsError(
            try RemoteServiceDiscoveryHouseArrestClient.validateArchive(
                bundleIdentifier: "com.example.notes", archiveURL: archive))
    }

    func testArchiveCannotDeclarePathsOutsideAllowedRoots() throws {
        let archive = try makeArchive(
            bundleIdentifier: "com.example.reader",
            access: .documents,
            paths: ["../../Library/secret.db"])
        defer { try? FileManager.default.removeItem(at: archive) }

        XCTAssertThrowsError(
            try RemoteServiceDiscoveryHouseArrestClient.validateArchive(
                bundleIdentifier: "com.example.reader", archiveURL: archive))
    }

    func testArchiveCannotIncludeCachePathsOrUnknownMembers() throws {
        let archive = try makeArchive(
            bundleIdentifier: "com.example.reader",
            access: .full,
            paths: ["Documents/notes.txt", "Library/Caches/index.db"])
        defer { try? FileManager.default.removeItem(at: archive) }

        XCTAssertThrowsError(
            try RemoteServiceDiscoveryHouseArrestClient.validateArchive(
                bundleIdentifier: "com.example.reader", archiveURL: archive))
    }

    private func makeArchive(
        bundleIdentifier: String,
        access: AppDataAccess,
        paths: [String]
    ) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("house-arrest-\(UUID().uuidString).zip")
        var writer = ZipArchiveWriter()
        for path in paths where AppDataBackupRules.normalise(path) != nil {
            try writer.addFile(path: path, data: Data("payload".utf8))
        }
        let manifest = Manifest(
            schemaVersion: 1,
            bundleIdentifier: bundleIdentifier,
            access: access,
            createdAt: Date(),
            includedPaths: paths)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try writer.addFile(
            path: "KagiStoreAppDataManifest.json",
            data: try encoder.encode(manifest))
        try writer.write(to: url)
        return url
    }
}
