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
        let writer = ZipArchiveWriter()
        try writer.add(Data("hello kagi".utf8), as: "hello.txt")
        try writer.add(Data(repeating: 0x5A, count: 300), as: "zeros.bin")

        let archive = ZipArchiveReader(data: writer.data())
        try archive.validate()

        XCTAssertEqual(archive.entryNames.sorted(), ["hello.txt", "zeros.bin"])
        let hello = try XCTUnwrap(archive.entry(named: "hello.txt"))
        XCTAssertEqual(hello.fileSize, Data("hello kagi".utf8).count)
        XCTAssertEqual(try hello.payload(), Data("hello kagi".utf8))
        XCTAssertEqual(try hello.checksum(), hello.crc32)
    }

    func testRoundTripCompressibleEntry() throws {
        // Long repetitive content forces the deflate branch, exercising
        // DeflateEncoder against the reader's inflate.
        let text = Array(repeating: "KagiStore fixed huffman block. ", count: 400)
            .joined()
        let payload = Data(text.utf8)

        let writer = ZipArchiveWriter()
        try writer.add(payload, as: "big.txt")

        let archive = ZipArchiveReader(data: writer.data())
        try archive.validate()
        let entry = try XCTUnwrap(archive.entry(named: "big.txt"))
        XCTAssertLessThan(entry.compressedSize, entry.fileSize,
                          "compressible data should shrink")
        let decoded = try entry.payload()
        XCTAssertEqual(decoded, payload)
        XCTAssertEqual(try entry.checksum(), entry.crc32)
    }

    func testExtractSkipsOtherPrefixes() throws {
        let writer = ZipArchiveWriter()
        try writer.add(Data("app".utf8), as: "Payload/App.app/Info.plist")
        try writer.add(Data("other".utf8), as: "other.txt")
        try writer.add(Data(), as: "Payload/App.app/", isDirectory: true)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-extract-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let archive = ZipArchiveReader(data: writer.data())
        try archive.extract(prefix: "Payload/", to: root)

        let extracted = root.appendingPathComponent("App.app/Info.plist")
        XCTAssertEqual(try Data(contentsOf: extracted), Data("app".utf8))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("other.txt").path))
    }

    func testWriterDirectoryEntriesAndFormat() throws {
        let writer = ZipArchiveWriter()
        try writer.addDirectory(at: "Payload/", modificationDate: nil)
        try writer.add(Data("x".utf8), as: "Payload/file.txt")

        let names = ZipArchiveReader(data: writer.data()).entryNames
        XCTAssertTrue(names.contains("Payload/"))
        XCTAssertTrue(names.contains("Payload/file.txt"))
    }

    // MARK: - IPA inspection

    func testInspectGeneratedBundle() throws {
        let writer = ZipArchiveWriter()
        try writer.add(Data(), as: "Payload/", isDirectory: true)
        try writer.add(Data(infoPlist().utf8),
                       as: "Payload/Demo.app/Info.plist")
        try writer.add(Data([0xCF, 0xFA, 0xED, 0xFE]), // truncated but valid magic
                       as: "Payload/Demo.app/Demo")
        try writer.add(Data("<plist></plist>".utf8),
                       as: "Payload/Demo.app/embedded.mobileprovision")

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("demo-\(UUID().uuidString).ipa")
        try writer.data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let info = try IPAInspector().inspect(contentsOf: url)
        XCTAssertEqual(info.bundleIdentifier, "com.example.demo")
        XCTAssertEqual(info.versionString, "2.1.0")
        XCTAssertEqual(info.displayName, "Demo App")
        XCTAssertEqual(info.executableName, "Demo")
        XCTAssertEqual(info.urlSchemes, ["demoapp"])
        XCTAssertTrue(info.isAdHocProvisioned)
        XCTAssertEqual(info.executableNames, ["Demo"])
    }

    func testInspectRejectsMissingBundleIdentifier() throws {
        let writer = ZipArchiveWriter()
        try writer.add(Data("<plist><dict></dict></plist>".utf8),
                       as: "Payload/Broken.app/Info.plist")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("broken-\(UUID().uuidString).ipa")
        try writer.data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try IPAInspector().inspect(contentsOf: url))
    }

    func testBundleInfoFromAppDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("bundle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let app = root.appendingPathComponent("App.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data(infoPlist().utf8).write(to: app.appendingPathComponent("Info.plist"))
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("PlugIns/Widget.appex"),
            withIntermediateDirectories: true)

        let info = try IPAInspector().bundleInfo(at: app)
        XCTAssertEqual(info.bundleIdentifier, "com.example.demo")
        XCTAssertEqual(info.pluginBundleIdentifiers, [])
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
