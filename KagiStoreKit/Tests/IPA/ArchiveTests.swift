//
//  ArchiveTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class ArchiveTests: XCTestCase {
    // MARK: - CRC-32

    func testCRC32KnownVector() {
        // The standard check value for "123456789".
        XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(CRC32.checksum(Data()), 0)
        XCTAssertEqual(CRC32.checksum(Data([0x00])), 0xD202_EF8D)
    }

    // MARK: - ZIP round trip

    func testRoundTripStoredEntries() throws {
        var writer = ZipArchiveWriter()
        try try writer.addFile(path: "hello.txt", data: Data("hello kagi".utf8))
        try writer.addFile(path: "zeros.bin", data: Data(repeating: 0x5A, count: 300))

        let archive = try ZipArchiveReader(data: writer.serialized())
        for entry in archive.allEntries { _ = try archive.extract(entry) }

        XCTAssertEqual(archive.allEntries.map(\.name).sorted(), ["hello.txt", "zeros.bin"])
        let hello = try XCTUnwrap(archive.entry(named: "hello.txt"))
        XCTAssertEqual(hello.uncompressedSize, Int64(Data("hello kagi".utf8).count))
        XCTAssertEqual(try archive.extract(hello), Data("hello kagi".utf8))
        XCTAssertEqual(CRC32.checksum(try archive.extract(hello)), hello.crc32)
    }

    func testRoundTripCompressibleEntry() throws {
        // Long repetitive content forces the deflate branch, exercising
        // DeflateEncoder against the reader's inflate.
        let text = Array(repeating: "KagiStore fixed huffman block. ", count: 400)
            .joined()
        let payload = Data(text.utf8)

        var writer = ZipArchiveWriter()
        try writer.addFile(path: "big.txt", data: payload)

        let archive = try ZipArchiveReader(data: writer.serialized())
        for entry in archive.allEntries { _ = try archive.extract(entry) }
        let entry = try XCTUnwrap(archive.entry(named: "big.txt"))
        XCTAssertLessThan(
            entry.compressedSize, entry.uncompressedSize,
            "compressible data should shrink")
        let decoded = try archive.extract(entry)
        XCTAssertEqual(decoded, payload)
        XCTAssertEqual(CRC32.checksum(decoded), entry.crc32)
    }

    func testExtractSkipsOtherPrefixes() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/App.app/Info.plist", data: Data("app".utf8))
        try writer.addFile(path: "other.txt", data: Data("other".utf8))
        try writer.addFile(path: "Payload/App.app/", data: Data())

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-extract-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let archive = try ZipArchiveReader(data: writer.serialized())
        try archive.extract(prefix: "Payload/", to: root)

        let extracted = root.appendingPathComponent("App.app/Info.plist")
        XCTAssertEqual(try Data(contentsOf: extracted), Data("app".utf8))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: root.appendingPathComponent("other.txt").path))
    }

    func testWriterDirectoryEntriesAndFormat() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/", data: Data())
        try writer.addFile(path: "Payload/file.txt", data: Data("x".utf8))

        let names = try ZipArchiveReader(data: writer.serialized()).allEntries.map(\.name)
        XCTAssertTrue(names.contains("Payload/"))
        XCTAssertTrue(names.contains("Payload/file.txt"))
    }

    // MARK: - IPA inspection

    func testInspectGeneratedBundle() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/", data: Data())
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: Data(infoPlist().utf8))
        try writer.addFile(
            path: "Payload/Demo.app/Demo",
            data: Data([0xCF, 0xFA, 0xED, 0xFE]))  // truncated but valid magic
        try writer.addFile(
            path: "Payload/Demo.app/embedded.mobileprovision",
            data: Data("<plist></plist>".utf8))

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("demo-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let info = try IPAInspector().inspect(contentsOf: url)
        XCTAssertEqual(info.bundleIdentifier, "com.example.demo")
        XCTAssertEqual(info.versionString, "2.1.0")
        XCTAssertEqual(info.displayName, "Demo App")
        XCTAssertEqual(info.executableName, "Demo")
        XCTAssertEqual(info.urlSchemes, ["demoapp"])
        XCTAssertTrue(info.hasEmbeddedProfile)
        XCTAssertTrue(info.extensions.isEmpty)
    }

    func testInspectRejectsMissingBundleIdentifier() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Broken.app/Info.plist",
            data: Data("<plist><dict></dict></plist>".utf8))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("broken-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try IPAInspector().inspect(contentsOf: url))
    }

    // MARK: - Helpers

    private func infoPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key><string>com.example.demo</string>
            <key>CFBundleName</key><string>Demo App</string>
            <key>CFBundleDisplayName</key><string>Demo App</string>
            <key>CFBundleShortVersionString</key><string>2.1.0</string>
            <key>CFBundleExecutable</key><string>Demo</string>
            <key>CFBundleURLTypes</key>
            <array>
                <dict>
                    <key>CFBundleURLSchemes</key>
                    <array><string>demoapp</string></array>
                </dict>
            </array>
        </dict>
        </plist>
        """
    }
}
