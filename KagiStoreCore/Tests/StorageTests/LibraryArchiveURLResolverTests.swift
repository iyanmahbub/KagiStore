// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class LibraryArchiveURLResolverTests: XCTestCase {
    func testResolvesStaleDocumentsContainerPathIntoCurrentContainer() throws {
        let root = try temporaryDirectory()
        let documents = root.appendingPathComponent("current/Documents", isDirectory: true)
        let support = root.appendingPathComponent("current/Library/Application Support", isDirectory: true)
        let relativeTail = "ImportedIPAs/6F4A-reader.ipa"
        let currentFile = documents.appendingPathComponent(relativeTail)
        try writeArchive(to: currentFile)
        let staleURL = URL(
            fileURLWithPath: "/var/mobile/Containers/Data/Application/old-container/Documents/\(relativeTail)"
        )

        let resolved = LibraryArchiveURLResolver.resolve(
            staleURL,
            documentsDirectory: documents,
            applicationSupportDirectory: support,
            fileManager: .default
        )

        XCTAssertEqual(resolved, currentFile.standardizedFileURL)
    }

    func testResolvesApplicationSupportTailAndFilenameOnlyFallback() throws {
        let root = try temporaryDirectory()
        let documents = root.appendingPathComponent("current/Documents", isDirectory: true)
        let support = root.appendingPathComponent("current/Library/Application Support", isDirectory: true)
        let supportFile = support.appendingPathComponent("KagiStore/IncomingImports/legacy.ipa")
        try writeArchive(to: supportFile)
        let staleSupportURL = URL(
            fileURLWithPath: "/var/mobile/Containers/Data/Application/old-container/Library/Application Support/"
                + "KagiStore/IncomingImports/legacy.ipa"
        )
        let resolvedSupportURL = LibraryArchiveURLResolver.resolve(
            staleSupportURL,
            documentsDirectory: documents,
            applicationSupportDirectory: support,
            fileManager: .default
        )
        XCTAssertEqual(resolvedSupportURL, supportFile.standardizedFileURL)

        let filenameOnlyURL = URL(fileURLWithPath: "/old-container/archives/legacy.ipa")
        XCTAssertEqual(
            LibraryArchiveURLResolver.resolve(
                filenameOnlyURL,
                documentsDirectory: documents,
                applicationSupportDirectory: support,
                fileManager: .default
            ),
            supportFile.standardizedFileURL
        )
    }

    func testContainerRelativeArchivePathResolvesAgainstCurrentDocumentsDirectory() throws {
        let root = try temporaryDirectory()
        let documents = root.appendingPathComponent("rotated-container/Documents", isDirectory: true)
        let relativePath = "Library/IPAs/app.ipa"
        let currentFile = documents.appendingPathComponent(relativePath)
        try writeArchive(to: currentFile)

        let resolved = LibraryArchiveURLResolver.resolve(
            relativePath: relativePath,
            documentsDirectory: documents,
            fileManager: .default
        )

        XCTAssertEqual(resolved, currentFile.standardizedFileURL)
        XCTAssertEqual(
            LibraryArchiveURLResolver.relativePath(for: currentFile, documentsDirectory: documents),
            relativePath
        )
    }

    func testRelativeArchivePathRejectsTraversalAndOutsideFiles() throws {
        let root = try temporaryDirectory()
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let outside = root.appendingPathComponent("outside.ipa")
        try writeArchive(to: outside)
        try writeArchive(to: documents.appendingPathComponent("Library/IPAs/app.ipa"))

        XCTAssertNil(LibraryArchiveURLResolver.resolve(
            relativePath: "../outside.ipa",
            documentsDirectory: documents,
            fileManager: .default
        ))
        XCTAssertNil(LibraryArchiveURLResolver.relativePath(for: outside, documentsDirectory: documents))
    }

    func testExistingStoredFilePathHasPriority() throws {
        let root = try temporaryDirectory()
        let documents = root.appendingPathComponent("current/Documents", isDirectory: true)
        let support = root.appendingPathComponent("current/Library/Application Support", isDirectory: true)
        let storedFile = root.appendingPathComponent("still-valid.ipa")
        try writeArchive(to: storedFile)

        let resolved = LibraryArchiveURLResolver.resolve(
            storedFile,
            documentsDirectory: documents,
            applicationSupportDirectory: support,
            fileManager: .default
        )

        XCTAssertEqual(resolved, storedFile.standardizedFileURL)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryArchiveURLResolver-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func writeArchive(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("ipa".utf8).write(to: url)
    }
}
