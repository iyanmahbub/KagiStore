//
//  ArchivePathTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Archive path safety and pre-signing preflight.
final class ArchivePathTests: XCTestCase {
    // MARK: - ArchivePathGuard

    func testNormalPathsAreSafe() {
        XCTAssertTrue(ArchivePathGuard.isSafe("Demo.app/Info.plist"))
        XCTAssertTrue(ArchivePathGuard.isSafe("Payload/Demo.app/Frame/F"))
        XCTAssertTrue(ArchivePathGuard.isSafe("a"))
    }

    func testTraversalAndAbsolutePathsAreRejected() {
        XCTAssertFalse(ArchivePathGuard.isSafe("../evil"))
        XCTAssertFalse(ArchivePathGuard.isSafe("Payload/../../evil"))
        XCTAssertFalse(ArchivePathGuard.isSafe("a/../b"))
        XCTAssertFalse(ArchivePathGuard.isSafe("/etc/passwd"))
        XCTAssertFalse(ArchivePathGuard.isSafe(""))
        XCTAssertFalse(ArchivePathGuard.isSafe("~/secrets"))
        XCTAssertFalse(ArchivePathGuard.isSafe("./relative"))
        XCTAssertFalse(ArchivePathGuard.isSafe("back\\slash"))
        XCTAssertFalse(ArchivePathGuard.isSafe("bad\u{0000}name"))
    }

    // MARK: - Preflight

    func testCleanPackagePassesPreflight() throws {
        let url = try makePackage(includeExecutable: true)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(PreflightCheck.check(url: url), [])
    }

    func testIntegrityValidatorDoesNotCallMetadataOnlyInspectionFullyVerified() throws {
        let url = try makePackage(includeExecutable: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = IPAPackageIntegrityValidator().validate(url)
        XCTAssertNotEqual(result.status, .blocked)
        XCTAssertNotEqual(result.status, .unavailable)
        XCTAssertNotNil(result.inspection)
        XCTAssertTrue(result.archiveMembersVerified)
        XCTAssertFalse(result.findings.contains { $0.id == "payload-crc" })
    }

    func testIntegrityValidatorFailsClosedForMalformedZip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("malformed-\(UUID().uuidString).ipa")
        try Data("not a zip archive".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = IPAPackageIntegrityValidator().validate(url)
        XCTAssertEqual(result.status, .unavailable)
        XCTAssertNotNil(result.blockers.first)
        XCTAssertNil(result.inspection)
    }

    func testIntegrityValidatorUsesWorkspaceRulesForMissingBundleExecutable() throws {
        let url = try makePackage(includeExecutable: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = IPAPackageIntegrityValidator().validate(url)
        XCTAssertEqual(result.status, .blocked)
        XCTAssertTrue(result.blockers.contains { $0.id == "package-tree-validation" })
        XCTAssertTrue(result.archiveMembersVerified)
    }

    func testIntegrityValidatorRejectsCaseFoldedArchivePaths() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/Demo.app/Info.plist", data: Data("a".utf8))
        try writer.addFile(path: "Payload/Demo.app/info.plisx", data: Data("b".utf8))
        let collision = try replacingMemberName(
            in: writer.serialized(),
            from: "Payload/Demo.app/info.plisx",
            to: "Payload/Demo.app/INFO.PLIST")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("case-collision-\(UUID().uuidString).ipa")
        try collision.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = IPAPackageIntegrityValidator().validate(url)
        XCTAssertEqual(result.status, .blocked)
        XCTAssertTrue(result.blockers.contains { $0.id.hasPrefix("path-collision-") })
    }

    func testMissingExecutableIsReported() throws {
        let url = try makePackage(includeExecutable: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let findings = PreflightCheck.check(url: url)
        guard case .missingExecutable(let path)? = findings.first else {
            return XCTFail("expected missingExecutable, got \(findings)")
        }
        XCTAssertTrue(path.hasSuffix("Demo.app/Demo"))
    }

    func testUnsafeEntryPathIsReportedBeforeAnythingElse() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: Data("<plist/>".utf8))
        try writer.addFile(path: "Payload/evil.txt", data: Data("nope".utf8))
        let archiveData = try replacingMemberName(
            in: writer.serialized(),
            from: "Payload/evil.txt",
            to: "Payload/../evilX")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("evil-\(UUID().uuidString).ipa")
        try archiveData.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let findings = PreflightCheck.check(url: url)
        guard case .unsafeEntryPath(let entry)? = findings.first else {
            return XCTFail("expected unsafeEntryPath, got \(findings)")
        }
        XCTAssertTrue(entry.contains(".."))
    }

    func testExtractionRefusesTraversalEntries() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/evil.txt", data: Data("nope".utf8))
        let data = try replacingMemberName(
            in: writer.serialized(),
            from: "Payload/evil.txt",
            to: "Payload/../evilX")
        let archive = try ZipArchiveReader(data: data)

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("extract-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: destination) }
        XCTAssertThrowsError(
            try archive.extract(prefix: "Payload/", to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    private func replacingMemberName(
        in archive: Data,
        from oldName: String,
        to newName: String
    ) throws -> Data {
        let oldBytes = Data(oldName.utf8)
        let newBytes = Data(newName.utf8)
        guard oldBytes.count == newBytes.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var result = archive
        for _ in 0..<2 {
            guard let range = result.range(of: oldBytes) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            result.replaceSubrange(range, with: newBytes)
        }
        return result
    }

    // MARK: - Fixture

    /// Builds a minimal package; the executable entry is optional so
    /// preflight can be made to fail on purpose.
    private func makePackage(includeExecutable: Bool) throws -> URL {
        let infoPlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>CFBundleIdentifier</key><string>com.example.demo</string>
                <key>CFBundleExecutable</key><string>Demo</string>
                <key>CFBundleName</key><string>Demo</string>
                <key>CFBundleShortVersionString</key><string>1.0</string>
                <key>CFBundleVersion</key><string>1</string>
            </dict>
            </plist>
            """
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: Data(infoPlist.utf8))
        if includeExecutable {
            // Mach-O magic; the inspector treats facts as best-effort.
            try writer.addFile(
                path: "Payload/Demo.app/Demo",
                data: Data([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01]))
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("preflight-\(UUID().uuidString).ipa")
        try writer.write(to: url)
        return url
    }
}
