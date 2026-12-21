//
//  IconEditBoundsTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Icon edits are validated before anything is written: an undecodable
/// or non-PNG payload is refused with a typed error and the bundle's
/// existing icons stay byte-for-byte untouched.
///
/// Re-expresses the bounded-icon scenarios — garbage must never reach
/// the bundle, a refused edit leaves the app unchanged — against
/// KagiStore's `PackageEditor`. Full reference budgets (downsampling,
/// byte caps, dimension caps) are not part of KagiStore's editor; see
/// the risk plan's M3 divergence notes.
final class IconEditBoundsTests: XCTestCase {
    /// A valid 1×1 PNG, the smallest payload the editor should accept.
    private static let validPNG = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private var appDirectory: URL!

    override func setUpWithError() throws {
        appDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("IconTests-\(UUID().uuidString)")
            .appendingPathComponent("Demo.app")
        try FileManager.default.createDirectory(
            at: appDirectory, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.demo",
            "CFBundleName": "Demo",
            "CFBundleExecutable": "Demo",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "42",
            "CFBundleIconFile": "AppIcon60x60",
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: appDirectory.appendingPathComponent("Info.plist"))
        try Data("old-icon-bytes".utf8).write(
            to: appDirectory.appendingPathComponent("AppIcon60x60.png"))
    }

    override func tearDownWithError() throws {
        if let appDirectory {
            try? FileManager.default.removeItem(
                at: appDirectory.deletingLastPathComponent())
        }
    }

    private func iconBytes() throws -> Data {
        try Data(contentsOf: appDirectory.appendingPathComponent("AppIcon60x60.png"))
    }

    private func plistVersion() throws -> String? {
        let data = try Data(contentsOf: appDirectory.appendingPathComponent("Info.plist"))
        let plist =
            try PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any]
        return plist?["CFBundleShortVersionString"] as? String
    }

    func testGarbageIconIsRefusedAndBundleUntouched() {
        let editor = PackageEditor()
        let options = PackageEditOptions(iconPNG: Data("not a png at all".utf8))
        XCTAssertThrowsError(try editor.apply(options, to: appDirectory)) { error in
            XCTAssertEqual(error as? PackageEditor.EditError, .invalidIcon)
        }
    }

    func testTruncatedPNGHeaderIsRefused() {
        let editor = PackageEditor()
        var fake = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        fake.append(Data(repeating: 0xAB, count: 32))  // signature, no image
        XCTAssertThrowsError(
            try editor.apply(PackageEditOptions(iconPNG: fake), to: appDirectory)
        ) { error in
            XCTAssertEqual(error as? PackageEditor.EditError, .invalidIcon)
        }
    }

    func testRefusedEditLeavesIconsAndMetadataAlone() throws {
        let beforeIcon = try iconBytes()
        let beforeVersion = try plistVersion()

        XCTAssertThrowsError(
            try PackageEditor().apply(
                PackageEditOptions(iconPNG: Data([0x00, 0x01, 0x02])),
                to: appDirectory))

        XCTAssertEqual(
            try iconBytes(), beforeIcon,
            "a refused icon must not corrupt the bundle's icons")
        XCTAssertEqual(try plistVersion(), beforeVersion)
    }

    func testValidPNGReplacesDeclaredIconFiles() throws {
        XCTAssertNotEqual(Self.validPNG, try iconBytes())
        try PackageEditor().apply(
            PackageEditOptions(iconPNG: Self.validPNG), to: appDirectory)
        XCTAssertEqual(
            try iconBytes(), Self.validPNG,
            "a decodable PNG is written over the declared icon")
    }

    func testValidEditStillUpdatesMetadata() throws {
        try PackageEditor().apply(
            PackageEditOptions(displayName: "Renamed", iconPNG: Self.validPNG),
            to: appDirectory)
        let data = try Data(contentsOf: appDirectory.appendingPathComponent("Info.plist"))
        let plist =
            try PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any]
        XCTAssertEqual(plist?["CFBundleDisplayName"] as? String, "Renamed")
        XCTAssertEqual(try iconBytes(), Self.validPNG)
    }
}
