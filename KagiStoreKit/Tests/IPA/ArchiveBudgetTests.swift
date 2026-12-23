//
//  ArchiveBudgetTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class ArchiveBudgetTests: XCTestCase {
    private func makeArchive() throws -> Data {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/Demo.app/one", data: Data(repeating: 1, count: 8))
        try writer.addFile(path: "Payload/Demo.app/two", data: Data(repeating: 2, count: 12))
        return try writer.serialized()
    }

    private func destination() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "archive-budget-\(UUID().uuidString)",
                isDirectory: true)
    }

    func testEntryCountLimitRejectsBeforeDestinationCreation() throws {
        let reader = try ZipArchiveReader(data: makeArchive())
        let output = destination()
        defer { try? FileManager.default.removeItem(at: output) }

        XCTAssertThrowsError(
            try reader.extract(
                prefix: "Payload/", to: output,
                limits: ArchiveExtractionLimits(
                    maximumEntryCount: 1,
                    maximumEntryBytes: 32,
                    maximumTotalBytes: 32,
                    minimumFreeBytes: 0))
        ) { error in
            guard let zipError = error as? ZipArchiveReader.ZipError,
                case .extractionLimitExceeded(
                    limit: "entry count", maximum: 1, actual: 2) = zipError
            else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testPerEntryAndAggregateExpandedByteLimitsAreEnforced() throws {
        let reader = try ZipArchiveReader(data: makeArchive())
        let perEntryOutput = destination()
        defer { try? FileManager.default.removeItem(at: perEntryOutput) }

        XCTAssertThrowsError(
            try reader.extract(
                prefix: "Payload/", to: perEntryOutput,
                limits: ArchiveExtractionLimits(
                    maximumEntryCount: 10,
                    maximumEntryBytes: 10,
                    maximumTotalBytes: 64,
                    minimumFreeBytes: 0))
        ) { error in
            guard let zipError = error as? ZipArchiveReader.ZipError,
                case .extractionLimitExceeded(
                    limit: "entry bytes", maximum: 10, actual: 12) = zipError
            else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: perEntryOutput.path))

        let totalOutput = destination()
        defer { try? FileManager.default.removeItem(at: totalOutput) }
        XCTAssertThrowsError(
            try reader.extract(
                prefix: "Payload/", to: totalOutput,
                limits: ArchiveExtractionLimits(
                    maximumEntryCount: 10,
                    maximumEntryBytes: 16,
                    maximumTotalBytes: 19,
                    minimumFreeBytes: 0))
        ) { error in
            guard let zipError = error as? ZipArchiveReader.ZipError,
                case .extractionLimitExceeded(
                    limit: "total expanded bytes", maximum: 19, actual: 20) = zipError
            else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: totalOutput.path))
    }

    func testDeflateDecoderStopsAtOutputBudget() throws {
        let plaintext = Data(repeating: 0x61, count: 4_096)
        let compressed = DeflateEncoder.compress(plaintext)

        XCTAssertEqual(
            try DeflateDecoder.inflate(
                compressed, expectedSize: plaintext.count,
                maximumOutputBytes: plaintext.count), plaintext)
        XCTAssertThrowsError(
            try DeflateDecoder.inflate(
                compressed, expectedSize: plaintext.count,
                maximumOutputBytes: 128)
        ) { error in
            XCTAssertEqual(
                error as? DeflateDecoder.DecodeError,
                .outputLimitExceeded)
        }
    }

    func testZipEntryCannotExceedItsDeclaredExpandedSizeDuringInflation() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/repetitive",
            data: Data(repeating: 0x61, count: 4_096))
        var archive = try writer.serialized()
        let signature = Data([0x50, 0x4B, 0x01, 0x02])
        let centralDirectory = try XCTUnwrap(archive.range(of: signature)?.lowerBound)
        archive.replaceSubrange(
            (centralDirectory + 24)..<(centralDirectory + 28),
            with: [0x80, 0x00, 0x00, 0x00])

        let reader = try ZipArchiveReader(data: archive)
        let entry = try XCTUnwrap(reader.entry(named: "Payload/Demo.app/repetitive"))
        XCTAssertThrowsError(try reader.extract(entry)) { error in
            XCTAssertEqual(
                error as? DeflateDecoder.DecodeError,
                .outputLimitExceeded)
        }
    }

    func testZstdDecoderStopsAtOutputBudget() throws {
        var frame = Data([0x28, 0xB5, 0x2F, 0xFD])
        frame.append(0x20)  // single segment
        frame.append(10)  // declared content size
        frame.append(0x53)  // last RLE block, ten output bytes
        frame.append(0x00)
        frame.append(0x00)
        frame.append(0x41)

        XCTAssertThrowsError(
            try ZstdDecoder.decode(
                frame, maximumOutputBytes: 9)
        ) { error in
            XCTAssertEqual(
                error as? ZstdDecoder.ZstdError,
                .outputLimitExceeded)
        }
        XCTAssertEqual(
            try ZstdDecoder.decode(frame, maximumOutputBytes: 10),
            Data(repeating: 0x41, count: 10))
    }

    func testMidExtractionCancellationRemovesNewStagingDirectory() throws {
        let reader = try ZipArchiveReader(data: makeArchive())
        let output = destination()
        defer { try? FileManager.default.removeItem(at: output) }
        var checks = 0

        XCTAssertThrowsError(
            try reader.extract(
                prefix: "Payload/", to: output,
                limits: ArchiveExtractionLimits(
                    maximumEntryCount: 10,
                    maximumEntryBytes: 32,
                    maximumTotalBytes: 64,
                    minimumFreeBytes: 0),
                cancellationCheck: {
                    checks += 1
                    if checks == 3 { throw CancellationError() }
                })
        ) { error in
            XCTAssertEqual(error as? ZipArchiveReader.ZipError, .cancelled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testCancellationBeforeExtractionCreatesNoDestination() throws {
        let reader = try ZipArchiveReader(data: makeArchive())
        let output = destination()
        defer { try? FileManager.default.removeItem(at: output) }

        XCTAssertThrowsError(
            try reader.extract(
                prefix: "Payload/", to: output,
                limits: ArchiveExtractionLimits(
                    maximumEntryCount: 10,
                    maximumEntryBytes: 32,
                    maximumTotalBytes: 64,
                    minimumFreeBytes: 0),
                cancellationCheck: { throw CancellationError() })
        ) { error in
            XCTAssertEqual(error as? ZipArchiveReader.ZipError, .cancelled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }
}
