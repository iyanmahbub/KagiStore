// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest

final class LibraryAppDataArchiveTests: XCTestCase {
    func testArchiveRoundTripRestoresFilesAndMetadata() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Source", isDirectory: true)
        let document = source.appendingPathComponent("Documents/state.json")
        try FileManager.default.createDirectory(at: document.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"page\":9}".utf8).write(to: document)
        try Data([1, 2, 3]).write(to: source.appendingPathComponent("Library-cache"))
        let archive = try LibraryAppDataArchive.snapshot(
            directory: source,
            bundleIdentifier: "com.example.reader",
            metadata: ["name": "Reader", "version": "4.2"]
        )
        let decoded = try LibraryAppDataArchive.decodeAndVerify(archive.encoded())
        XCTAssertEqual(decoded, archive)

        try decoded.restoreAtomically(to: root.appendingPathComponent("Container"))
        XCTAssertEqual(
            try Data(contentsOf: root.appendingPathComponent("Container/Documents/state.json")),
            Data("{\"page\":9}".utf8)
        )
    }

    func testArchiveRejectsChangedPayloadAndUnsafePaths() throws {
        let payload = LibraryAppDataArchive.Payload(
            bundleIdentifier: "com.example.reader",
            metadata: [:],
            files: ["Documents/state": Data([1])]
        )
        let archive = try LibraryAppDataArchive(payload: payload)
        let decodedObject = try JSONSerialization.jsonObject(with: archive.encoded())
        var tampered = try XCTUnwrap(decodedObject as? [String: Any])
        tampered["sha256"] = String(repeating: "0", count: 64)
        let tamperedData = try JSONSerialization.data(withJSONObject: tampered)
        XCTAssertThrowsError(try LibraryAppDataArchive.decodeAndVerify(tamperedData))

        let unsafe = LibraryAppDataArchive.Payload(
            bundleIdentifier: "com.example.reader",
            metadata: [:],
            files: ["../outside": Data([1])]
        )
        let invalid = try LibraryAppDataArchive(payload: unsafe)
        XCTAssertThrowsError(try invalid.restoreAtomically(to: FileManager.default.temporaryDirectory))
    }
}
