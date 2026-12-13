// Copyright (c) KagiStore. All rights reserved.

import CCompression
import Foundation
import KagiStoreMachO
import XCTest
@testable import KagiStoreArchives

final class ZipArchiveServiceTests: XCTestCase {
    private func makeStagingDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiArchive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testCCompressionStreamsInflationToFileDescriptor() throws {
        let payload = Data(repeating: 0x5A, count: 768 * 1_024)
        var compressed = Data(repeating: 0, count: payload.count + 4_096)
        let compressedCount = payload.withUnsafeBytes { source in
            compressed.withUnsafeMutableBytes { destination in
                kagi_compression_encode_buffer(
                    destination.bindMemory(to: UInt8.self).baseAddress,
                    destination.count,
                    source.bindMemory(to: UInt8.self).baseAddress,
                    source.count,
                    Int32(KAGI_COMPRESSION_ZLIB)
                )
            }
        }
        XCTAssertGreaterThan(compressedCount, 0)
        compressed = Data(compressed.prefix(compressedCount))

        let root = try makeStagingDirectory()
        let sourceURL = root.appendingPathComponent("compressed.bin")
        let outputURL = root.appendingPathComponent("inflated.bin")
        try compressed.write(to: sourceURL)
        XCTAssertTrue(FileManager.default.createFile(atPath: outputURL.path, contents: nil))
        let sourceHandle = try FileHandle(forReadingFrom: sourceURL)
        let outputHandle = try FileHandle(forWritingTo: outputURL)
        defer {
            try? sourceHandle.close()
            try? outputHandle.close()
        }
        var decodedLength: UInt64 = 0
        let status = kagi_compression_decode_fd_region(
            Int32(sourceHandle.fileDescriptor),
            0,
            UInt64(compressed.count),
            Int32(outputHandle.fileDescriptor),
            UInt64(payload.count),
            &decodedLength
        )
        XCTAssertEqual(status, 0)
        XCTAssertEqual(decodedLength, UInt64(payload.count))
        try outputHandle.synchronize()
        XCTAssertEqual(try Data(contentsOf: outputURL), payload)
    }

    func testRoundTripPreservesFileContentsAndDirectories() throws {
        let staged = try makeStagingDirectory()
        let nested = staged.appendingPathComponent("Payload/Example.app", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let manifestURL = staged.appendingPathComponent("Payload/Example.app/Info.plist")
        try Data("manifest".utf8).write(to: manifestURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: manifestURL.path)
        try Data([0xCF, 0xFA, 0xED, 0xFE]).write(to: nested.appendingPathComponent("Example"))

        let archive = staged.appendingPathComponent("Example.ipa")
        try ZipArchiveService.createArchive(from: staged, to: archive)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))

        let entries = try ZipArchiveService.readEntries(from: Data(contentsOf: archive))
        let manifest = try XCTUnwrap(entries.first { $0.path == "Payload/Example.app/Info.plist" })
        XCTAssertEqual(manifest.posixPermissions, 0o640)
        XCTAssertTrue(entries.contains { $0.path == "Payload/Example.app/Example" })
        XCTAssertTrue(entries.contains { $0.isDirectory && $0.path.hasPrefix("Payload/") })
    }

    func testTipaMetadataExtractionRoundTrip() throws {
        let manifest: [String: Any] = [
            "CFBundleIdentifier": "com.example.tipa",
            "CFBundleName": "Tipa Fixture",
            "CFBundleShortVersionString": "2.1"
        ]
        let manifestData = try PropertyListSerialization.data(
            fromPropertyList: manifest,
            format: .xml,
            options: 0
        )
        let tipa = try ZipArchiveService.writeEntries([
            ZipArchiveService.Entry(path: "Payload/Fixture.app/Info.plist", data: manifestData)
        ])
        let archiveURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("fixture-\(UUID().uuidString).tipa")
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        try tipa.write(to: archiveURL)
        let entries = try ZipArchiveService.readEntries(from: Data(contentsOf: archiveURL))
        let metadata = try XCTUnwrap(entries.first { $0.path == "Payload/Fixture.app/Info.plist" })
        let decoded = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: metadata.data, format: nil) as? [String: String]
        )
        XCTAssertEqual(decoded["CFBundleIdentifier"], "com.example.tipa")
    }

    func testZIP64ArchiveRoundTripAndExtraction() throws {
        let entries = [
            ZipArchiveService.Entry(path: "Payload/SelfTest.app/Info.plist", data: Data("fixture".utf8)),
            ZipArchiveService.Entry(path: "Payload/SelfTest.app/App", data: Data([0xCA, 0xFE]))
        ]
        let archive = try ZipArchiveService.writeEntries(entries, format: .zip64)
        let decoded = try ZipArchiveService.readEntries(from: archive)

        XCTAssertEqual(decoded.map(\.path), entries.map(\.path))
        XCTAssertEqual(decoded.map(\.data), entries.map(\.data))

        let destination = try makeStagingDirectory()
        try ZipArchiveService.extractArchive(data: archive, to: destination)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("Payload/SelfTest.app/App").path
            )
        )
    }

    func testCompact660ByteZIP64ArchiveStreamsWithoutOffsetOverrun() throws {
        var state: UInt32 = 0x5A17
        let payload = Data((0..<412).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: state >> 16)
        })
        let entry = ZipArchiveService.Entry(path: "Payload/Fixture.app/App", data: payload)
        let archive = try ZipArchiveService.writeEntries([entry], format: .zip64)
        XCTAssertEqual(archive.count, 660)

        let root = try makeStagingDirectory()
        let archiveURL = root.appendingPathComponent("Compact.ipa")
        try archive.write(to: archiveURL)
        let destination = root.appendingPathComponent("Extracted", isDirectory: true)

        try ZipArchiveService.extractArchive(
            at: archiveURL,
            to: destination,
            maximumUncompressedBytes: 1_024
        )

        let extracted = try Data(contentsOf: destination.appendingPathComponent("Payload/Fixture.app/App"))
        XCTAssertEqual(extracted, payload)
    }

    func testExtractionRejectsTraversalEntries() throws {
        let staged = try makeStagingDirectory()
        try Data("escape".utf8).write(to: staged.appendingPathComponent("safe.txt"))
        let archive = staged.appendingPathComponent("Safe.zip")
        try ZipArchiveService.createArchive(from: staged, to: archive)

        let destination = try makeStagingDirectory()
        try ZipArchiveService.extractArchive(at: archive, to: destination)

        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("safe.txt").path))
        let escapedURL = destination.deletingLastPathComponent().appendingPathComponent("escape")
        XCTAssertFalse(FileManager.default.fileExists(atPath: escapedURL.path))
    }

    func testFileBackedStreamingExtractionRoundTripsAndHonorsSizeLimit() throws {
        let staged = try makeStagingDirectory()
        let appDirectory = staged.appendingPathComponent("Payload/Example.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appDirectory, withIntermediateDirectories: true)
        let payload = Data(repeating: 0x5A, count: 128 * 1_024)
        try payload.write(to: appDirectory.appendingPathComponent("App"))
        let archive = staged.appendingPathComponent("Example.tipa")
        try ZipArchiveService.createArchive(from: staged, to: archive)

        let destination = try makeStagingDirectory()
        try ZipArchiveService.extractArchive(at: archive, to: destination, maximumUncompressedBytes: 128 * 1_024)
        let extracted = try Data(contentsOf: destination.appendingPathComponent("Payload/Example.app/App"))
        XCTAssertEqual(extracted, payload)

        let limitedDestination = try makeStagingDirectory()
        XCTAssertThrowsError(
            try ZipArchiveService.extractArchive(
                at: archive,
                to: limitedDestination,
                maximumUncompressedBytes: 128 * 1_023
            )
        )
    }

    func testStreamingExtractionAcceptsStandardBundlePathWrittenAsArchiveEntry() throws {
        let info = Data("self-test-metadata".utf8)
        let archiveData = try ZipArchiveService.writeEntries([
            ZipArchiveService.Entry(path: "Payload/SelfTest.app/Info.plist", data: info),
            ZipArchiveService.Entry(path: "Payload/SelfTest.app/SelfTest", data: Data([0xCA, 0xFE]))
        ], format: .zip64)
        let root = try makeStagingDirectory()
        let archiveURL = root.appendingPathComponent("SelfTest.ipa")
        try archiveData.write(to: archiveURL)
        let destination = root.appendingPathComponent("Extracted", isDirectory: true)

        try ZipArchiveService.extractArchive(
            at: archiveURL,
            to: destination,
            maximumUncompressedBytes: 1_024
        )

        let extractedInfo = destination.appendingPathComponent("Payload/SelfTest.app/Info.plist")
        XCTAssertEqual(try Data(contentsOf: extractedInfo), info)
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("Payload/SelfTest.app/SelfTest")),
            Data([0xCA, 0xFE])
        )
    }

    func testStreamingExtractionRejectsUnsafePathComponents() throws {
        let root = try makeStagingDirectory()
        let unsafePaths = ["../escape", "Payload/../../escape", "/absolute", "Payload\\App.app", "bad\u{0}name"]
        for (index, path) in unsafePaths.enumerated() {
            let archiveData = try ZipArchiveService.writeEntries([
                ZipArchiveService.Entry(path: path, data: Data("unsafe".utf8))
            ])
            let archiveURL = root.appendingPathComponent("Unsafe-\(index).ipa")
            try archiveData.write(to: archiveURL)
            let destination = root.appendingPathComponent("Extracted-\(index)", isDirectory: true)
            XCTAssertThrowsError(
                try ZipArchiveService.extractArchive(at: archiveURL, to: destination, maximumUncompressedBytes: 1_024),
                "Expected unsafe entry path to be rejected: \(path)"
            )
        }
    }

    func testReadEntriesEnforcesAggregateUncompressedSizeLimit() throws {
        let staged = try makeStagingDirectory()
        try Data(repeating: 0x41, count: 4).write(to: staged.appendingPathComponent("a.bin"))
        try Data(repeating: 0x42, count: 5).write(to: staged.appendingPathComponent("b.bin"))
        let archive = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiArchive-\(UUID().uuidString).zip")
        addTeardownBlock { try? FileManager.default.removeItem(at: archive) }
        try ZipArchiveService.createArchive(from: staged, to: archive)
        let data = try Data(contentsOf: archive)

        XCTAssertNoThrow(try ZipArchiveService.readEntries(from: data, maximumUncompressedBytes: 9))
        XCTAssertThrowsError(try ZipArchiveService.readEntries(from: data, maximumUncompressedBytes: 8))
    }

    func testSanitizeRelativePathRejectsAbsoluteAndParentTraversal() {
        XCTAssertNil(ZipArchiveService.sanitizeRelativePath("/etc/passwd"))
        XCTAssertNil(ZipArchiveService.sanitizeRelativePath("../../escape"))
        XCTAssertNil(ZipArchiveService.sanitizeRelativePath("a/../../escape"))
        XCTAssertNil(ZipArchiveService.sanitizeRelativePath("..\\escape"))
        XCTAssertNil(ZipArchiveService.sanitizeRelativePath("Payload\\App.app\\Info.plist"))
        XCTAssertNil(ZipArchiveService.sanitizeRelativePath("C:/Windows/system.ini"))
        XCTAssertNil(ZipArchiveService.sanitizeRelativePath("Payload/\u{0}Info.plist"))
        XCTAssertEqual(
            ZipArchiveService.sanitizeRelativePath("Payload/App.app/Info.plist"),
            "Payload/App.app/Info.plist"
        )
        XCTAssertEqual(ZipArchiveService.sanitizeRelativePath("./Payload//App.app"), "Payload/App.app")
    }

    func testArchiveInspectorListsMembersWithoutExtracting() throws {
        let staged = try makeStagingDirectory()
        let app = staged.appendingPathComponent("Payload/Example.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("plist".utf8).write(to: app.appendingPathComponent("Info.plist"))

        let archive = staged.appendingPathComponent("Example.ipa")
        try ZipArchiveService.createArchive(from: staged, to: archive)

        let names = try ArchiveInspector.entries(in: Data(contentsOf: archive))
        XCTAssertTrue(names.contains("Payload/Example.app/Info.plist"))
        XCTAssertTrue(names.contains { $0.hasSuffix("Example.app/") })
    }

    func testArchiveInspectorRejectsTruncatedData() {
        XCTAssertThrowsError(try ArchiveInspector.entries(in: Data([0x50, 0x4b]))) { error in
            XCTAssertEqual(error as? ArchiveInspector.InspectionError, .unsupportedArchive)
        }
    }
}
