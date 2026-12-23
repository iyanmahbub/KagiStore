//
//  FileBackedArchiveTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

private final class ArchiveProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(Int, Int)] = []

    func append(_ completed: Int, _ total: Int) {
        lock.lock()
        recorded.append((completed, total))
        lock.unlock()
    }

    var values: [(Int, Int)] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

final class FileBackedArchiveTests: XCTestCase {
    private func fixture(_ payload: Data) throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("file-backed-zip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent("package.ipa")
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/Demo.app/Info.plist", data: Data("plist".utf8))
        try writer.addFile(path: "Payload/Demo.app/Assets/data.bin", data: payload)
        try writer.serialized().write(to: archive)
        return (root, archive)
    }

    func testFileBackedExtractionWritesAndVerifiesCompressedMember() throws {
        let payload = Data(repeating: 0x5A, count: 2 * 1_024 * 1_024)
        let (root, archiveURL) = try fixture(payload)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try FileBackedZipArchiveReader(contentsOf: archiveURL)
        let destination = root.appendingPathComponent("stage", isDirectory: true)
        let progress = ArchiveProgressRecorder()

        try archive.extract(
            prefix: "Payload/", to: destination,
            limits: ArchiveExtractionLimits(
                maximumEntryCount: 10,
                maximumEntryBytes: 3 * 1_024 * 1_024,
                maximumTotalBytes: 3 * 1_024 * 1_024,
                minimumFreeBytes: 0),
            onEntryProgress: { completed, total in
                progress.append(completed, total)
            })

        let extracted = try Data(
            contentsOf:
                destination
                .appendingPathComponent("Demo.app/Assets/data.bin"))
        XCTAssertEqual(extracted, payload)
        XCTAssertEqual(progress.values.first?.0, 0)
        XCTAssertEqual(progress.values.last?.0, 2)
        XCTAssertEqual(progress.values.last?.1, 2)
    }

    func testExpandedSizeLimitRejectsBeforeDestinationCreation() throws {
        let (root, archiveURL) = try fixture(Data(repeating: 1, count: 4096))
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try FileBackedZipArchiveReader(contentsOf: archiveURL)
        let destination = root.appendingPathComponent("limited", isDirectory: true)
        XCTAssertThrowsError(
            try archive.extract(
                prefix: "Payload/", to: destination,
                limits: ArchiveExtractionLimits(
                    maximumEntryCount: 10,
                    maximumEntryBytes: 1024,
                    maximumTotalBytes: 4096,
                    minimumFreeBytes: 0)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testCancelledFileBackedWriteCleansOutputStagingFile() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cancelled-zip-write-\(UUID().uuidString)", isDirectory: true)
        let inputDirectory = root.appendingPathComponent("input", isDirectory: true)
        try FileManager.default.createDirectory(
            at: inputDirectory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = inputDirectory.appendingPathComponent("large.bin")
        try Data(repeating: 0x41, count: 2 * 1_024 * 1_024).write(to: source)

        var writer = ZipArchiveWriter()
        try writer.addFile(path: "large.bin", sourceURL: source)
        let control = ArchiveExtractionControl()
        control.cancel()
        let output = root.appendingPathComponent("cancelled.ipa")

        XCTAssertThrowsError(try writer.write(to: output, control: control)) { error in
            XCTAssertTrue(error is CancellationError, "expected cancellation, got \(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["input"])
    }

    func testPreCancelledExtractionDoesNotCreateStagingDirectory() throws {
        let (root, archiveURL) = try fixture(Data("data".utf8))
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try FileBackedZipArchiveReader(contentsOf: archiveURL)
        let destination = root.appendingPathComponent("cancelled", isDirectory: true)
        let control = ArchiveExtractionControl()
        control.cancel()
        XCTAssertThrowsError(
            try archive.extract(
                prefix: "Payload/", to: destination,
                control: control))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}
