// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class LibraryArchiveInboxTests: XCTestCase {
    func testCompletedDownloadIsPersistedAtStableLibraryPath() throws {
        let root = try temporaryDirectory()
        let source = root.appendingPathComponent("temporary-download.ipa")
        let library = root.appendingPathComponent("Library", isDirectory: true)
        let downloadID = UUID()
        let payload = Data("ipa payload".utf8)
        try payload.write(to: source)

        let first = try LibraryArchiveInbox.persistCompletedDownload(
            from: source,
            downloadID: downloadID,
            into: library
        )
        let repeated = try LibraryArchiveInbox.persistCompletedDownload(
            from: source,
            downloadID: downloadID,
            into: library
        )

        XCTAssertEqual(first, repeated)
        XCTAssertTrue(first.path.contains("Library/download-\(downloadID.uuidString)-temporary-download.ipa"))
        XCTAssertEqual(try Data(contentsOf: first), payload)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRejectsUnsupportedArchive() throws {
        let root = try temporaryDirectory()
        let deb = root.appendingPathComponent("package.deb")
        try Data("deb".utf8).write(to: deb)

        XCTAssertThrowsError(try LibraryArchiveInbox.persistCompletedDownload(
            from: deb,
            downloadID: UUID(),
            into: root.appendingPathComponent("Library")
        )) { error in
            XCTAssertEqual(error as? LibraryArchiveInbox.InboxError, .unsupportedArchive)
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiLibraryInboxTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
