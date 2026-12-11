// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class SecurityScopedFileCopierTests: XCTestCase {
    func testCopiesFileToPersistentStagingDirectoryWithAtomicDestination() throws {
        let root = try temporaryDirectory()
        let source = root.appendingPathComponent("remote file.ipa")
        let destination = root.appendingPathComponent("staged", isDirectory: true)
        let payload = Data("package".utf8)
        try payload.write(to: source)

        let copied = try SecurityScopedFileCopier.copy(from: source, to: destination)

        XCTAssertTrue(copied.lastPathComponent.hasSuffix("-remote file.ipa"))
        XCTAssertEqual(try Data(contentsOf: copied), payload)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path).count, 1)
    }

    func testCopiesFrameworkPackageAsAFileProviderDirectory() throws {
        let root = try temporaryDirectory()
        let source = root.appendingPathComponent("Sample.framework", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let executable = source.appendingPathComponent("Sample")
        try Data("mach-o".utf8).write(to: executable)
        let destination = try temporaryDirectory()

        let copied = try SecurityScopedFileCopier.copy(from: source, to: destination)

        XCTAssertEqual(try Data(contentsOf: copied.appendingPathComponent("Sample")), Data("mach-o".utf8))
    }

    func testRejectsOversizedFilesWithoutLeavingPartialStagingFiles() throws {
        let root = try temporaryDirectory()
        let source = root.appendingPathComponent("large.deb")
        let destination = root.appendingPathComponent("staged", isDirectory: true)
        try Data(repeating: 0x5A, count: 32).write(to: source)

        XCTAssertThrowsError(
            try SecurityScopedFileCopier.copy(from: source, to: destination, maximumSize: 8)
        ) { error in
            XCTAssertEqual(error as? SecurityScopedFileCopier.CopyError, .exceedsMaximumSize)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path).count, 0)
    }

    func testApplicationSupportPathUsesKagiStoreImportStaging() throws {
        let root = try temporaryDirectory()
        let manager = FileManager.default
        let support = root.appendingPathComponent("Application Support", isDirectory: true)
        let path = try SecurityScopedFileCopier.applicationSupportDirectory(
            fileManager: manager,
            baseDirectory: support
        )
        XCTAssertTrue(path.path.hasSuffix("Application Support/KagiStore/IncomingImports"))
        XCTAssertTrue(manager.fileExists(atPath: path.path))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiImportTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
