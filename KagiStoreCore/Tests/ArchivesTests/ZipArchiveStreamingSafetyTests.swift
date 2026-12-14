// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStoreArchives

final class ZipArchiveStreamingSafetyTests: XCTestCase {
    private func posixPermissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap((attributes[.posixPermissions] as? NSNumber)?.intValue)
    }

    private func makeStagingDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStreamingArchive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testStreamingExtractionAcceptsRelativeIPAPaths() throws {
        let root = try makeStagingDirectory()
        let archive = root.appendingPathComponent("valid.ipa")
        let output = root.appendingPathComponent("extracted", isDirectory: true)
        let data = try ZipArchiveService.writeEntries([
            ZipArchiveService.Entry(path: "Payload/Example.app/Info.plist", data: Data("plist".utf8)),
            ZipArchiveService.Entry(
                path: "Payload/Example.app/Frameworks/Example.framework/Example",
                data: Data([1, 2, 3])
            )
        ])
        try data.write(to: archive)

        XCTAssertNoThrow(try ZipArchiveService.extractArchive(at: archive, to: output))
        XCTAssertEqual(
            try Data(contentsOf: output.appendingPathComponent("Payload/Example.app/Info.plist")),
            Data("plist".utf8)
        )
    }

    func testStreamingExtractionRejectsUnsafeArchivePaths() throws {
        let root = try makeStagingDirectory()
        let unsafePaths = [
            "../escape.txt",
            "/absolute/escape.txt",
            "Payload\\\\Example.app\\\\Info.plist",
            "Payload/Example.app/\u{0}Info.plist"
        ]

        for (index, path) in unsafePaths.enumerated() {
            let archive = root.appendingPathComponent("unsafe-\(index).zip")
            let output = root.appendingPathComponent("extracted-\(index)", isDirectory: true)
            let data = try ZipArchiveService.writeEntries([
                ZipArchiveService.Entry(path: path, data: Data("blocked".utf8))
            ])
            try data.write(to: archive)
            XCTAssertThrowsError(try ZipArchiveService.extractArchive(at: archive, to: output), path)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escape.txt").path))
    }

    func testStreamingExtractionPreservesOrdinaryPermissionsButStripsSetIDBits() throws {
        let root = try makeStagingDirectory()
        let archive = root.appendingPathComponent("permissions.zip")
        let output = root.appendingPathComponent("extracted", isDirectory: true)
        let data = try ZipArchiveService.writeEntries([
            ZipArchiveService.Entry(
                path: "Payload/Example.app/readonly",
                data: Data("read-only".utf8),
                posixPermissions: 0o444
            ),
            ZipArchiveService.Entry(
                path: "Payload/Example.app/executable",
                data: Data("binary".utf8),
                posixPermissions: 0o4744
            )
        ])
        try data.write(to: archive)

        try ZipArchiveService.extractArchive(at: archive, to: output)

        XCTAssertEqual(
            try posixPermissions(of: output.appendingPathComponent("Payload/Example.app/readonly")),
            0o444
        )
        XCTAssertEqual(
            try posixPermissions(of: output.appendingPathComponent("Payload/Example.app/executable")),
            0o744
        )
    }

    func testStreamingExtractionRejectsPreexistingSymlinkEscape() throws {
        let root = try makeStagingDirectory()
        let output = root.appendingPathComponent("extract-root", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: output.appendingPathComponent("Payload", isDirectory: true),
            withDestinationURL: outside
        )
        let archive = root.appendingPathComponent("symlink.zip")
        let data = try ZipArchiveService.writeEntries([
            ZipArchiveService.Entry(path: "Payload/escape.txt", data: Data("blocked".utf8))
        ])
        try data.write(to: archive)

        XCTAssertThrowsError(try ZipArchiveService.extractArchive(at: archive, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("escape.txt").path))
    }
}
