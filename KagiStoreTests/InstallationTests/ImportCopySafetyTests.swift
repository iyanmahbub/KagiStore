//
//  ImportCopySafetyTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Import staging safety: only regular files (or supported package
/// bundles) are copied, symbolic links are refused with their targets
/// left alone, size limits are enforced, and caller-supplied names
/// cannot escape the destination directory.
///
/// Re-expresses the transfer-files scenarios — refuse links, keep the
/// secret target untouched, roll back the partial copy, keep existing
/// files — against KagiStore's `SecurityScopedFileCopier`.
final class ImportCopySafetyTests: XCTestCase {
    private var root: URL!
    private var source: URL!
    private var destination: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImportCopy-\(UUID().uuidString)")
        source = root.appendingPathComponent("source")
        destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(
            at: source,
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: destination,
            withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func destinationContents() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: destination.path)
    }

    func testRegularFileCopiesWithItsContentIntact() throws {
        let file = source.appendingPathComponent("package.ipa")
        try Data("package-bytes".utf8).write(to: file)

        let copied = try SecurityScopedFileCopier.copy(from: file, to: destination)
        XCTAssertEqual(try Data(contentsOf: copied), Data("package-bytes".utf8))
        XCTAssertTrue(
            copied.lastPathComponent.hasSuffix("package.ipa"),
            "the staged name keeps the original file name")
        XCTAssertEqual(try destinationContents().count, 1)
    }

    func testSymbolicLinkSourceIsRefusedAndTargetSurvives() throws {
        let secret = source.appendingPathComponent("secret.txt")
        try Data("top secret".utf8).write(to: secret)
        let link = source.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: secret.path)

        XCTAssertThrowsError(
            try SecurityScopedFileCopier.copy(from: link, to: destination)
        ) { error in
            XCTAssertEqual(
                error as? SecurityScopedFileCopier.CopyError,
                .notRegularFile)
        }
        XCTAssertEqual(
            try destinationContents(), [],
            "a refused link leaves nothing behind")
        XCTAssertEqual(
            try Data(contentsOf: secret), Data("top secret".utf8),
            "the link's target is never touched")
    }

    func testPlainDirectorySourceIsRefused() throws {
        let folder = source.appendingPathComponent("folder")
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true)
        XCTAssertThrowsError(
            try SecurityScopedFileCopier.copy(from: folder, to: destination)
        ) { error in
            XCTAssertEqual(
                error as? SecurityScopedFileCopier.CopyError,
                .notRegularFile)
        }
        XCTAssertEqual(try destinationContents(), [])
    }

    func testOversizedFileIsRefusedBeforeItLands() throws {
        let file = source.appendingPathComponent("big.bin")
        try Data(repeating: 0x7A, count: 4_096).write(to: file)

        XCTAssertThrowsError(
            try SecurityScopedFileCopier.copy(
                from: file, to: destination, maximumSize: 1_024)
        ) { error in
            XCTAssertEqual(
                error as? SecurityScopedFileCopier.CopyError,
                .exceedsMaximumSize)
        }
        XCTAssertEqual(
            try destinationContents(), [],
            "the size guard must not leave a partial copy")
    }

    func testPreferredNameCannotEscapeTheDestination() throws {
        let file = source.appendingPathComponent("payload.txt")
        try Data("payload".utf8).write(to: file)

        let copied = try SecurityScopedFileCopier.copy(
            from: file, to: destination, preferredName: "../../evil.txt")
        XCTAssertEqual(
            copied.deletingLastPathComponent().path,
            destination.path,
            "traversal in the preferred name is neutralized")
        XCTAssertTrue(
            copied.lastPathComponent.hasSuffix("-evil.txt"),
            "staged under the sanitized name, got \(copied.lastPathComponent)")
        XCTAssertFalse(copied.lastPathComponent.contains(".."))
        XCTAssertEqual(try Data(contentsOf: copied), Data("payload".utf8))
    }

    func testMissingSourceIsAControlledFailure() throws {
        let missing = source.appendingPathComponent("absent.txt")
        XCTAssertThrowsError(
            try SecurityScopedFileCopier.copy(from: missing, to: destination)
        ) { error in
            XCTAssertNotNil(error as? SecurityScopedFileCopier.CopyError)
        }
        XCTAssertEqual(try destinationContents(), [])
    }
}
