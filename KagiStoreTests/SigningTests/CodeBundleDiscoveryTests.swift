//
//  CodeBundleDiscoveryTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Which directories the signing walk treats as nested code.
///
/// The distinction matters both ways. A `.bundle` is a resource bundle unless
/// it declares itself with an Info.plist, so a package that ships a plain
/// resource directory must still sign; an app, extension, framework, XPC
/// service or test bundle is code and is malformed without metadata, so it must
/// keep failing rather than be quietly signed as a directory.
final class CodeBundleDiscoveryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagistore-discovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        try super.tearDownWithError()
    }

    // MARK: - Fixtures

    private func writePlist(_ values: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: values, format: .xml, options: 0)
        try data.write(to: url)
    }

    /// A main app with a readable Info.plist and its executable present.
    @discardableResult
    private func makeApp() throws -> URL {
        let app = root.appendingPathComponent("Payload/Host.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try writePlist(
            ["CFBundleIdentifier": "com.example.host", "CFBundleExecutable": "Host"],
            to: app.appendingPathComponent("Info.plist"))
        try Data([0xCF, 0xFA, 0xED, 0xFE]).write(to: app.appendingPathComponent("Host"))
        return app
    }

    private func makeDirectory(_ relativePath: String, in app: URL) throws -> URL {
        let url = app.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func validate(_ app: URL) throws {
        try BundleSigningSupport.validateCodeBundleMetadata(
            in: app, signedIdentifier: "com.example.host")
    }

    // MARK: - Resource bundles

    func testResourceBundleWithoutInfoPlistIsNotNestedCode() throws {
        let app = try makeApp()
        let bundle = try makeDirectory("Resources/Assets.bundle", in: app)
        try Data("payload".utf8).write(to: bundle.appendingPathComponent("data.bin"))
        XCTAssertNoThrow(try validate(app))
    }

    func testResourceBundleWithoutInfoPlistIsSkippedEvenWhenItHoldsAMachO() throws {
        let app = try makeApp()
        let bundle = try makeDirectory("Resources/Assets.bundle", in: app)
        try Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
            .write(to: bundle.appendingPathComponent("helper.dylib"))
        XCTAssertNoThrow(try validate(app))
    }

    func testResourceBundleWithInfoPlistIsTreatedAsNestedCode() throws {
        let app = try makeApp()
        let bundle = try makeDirectory("Resources/Assets.bundle", in: app)
        try writePlist(["CFBundleIdentifier": "com.example.host.assets"], to: bundle.appendingPathComponent("Info.plist"))
        XCTAssertNoThrow(try validate(app))
    }

    func testDeclaredResourceBundleNeedsNoExecutable() throws {
        let app = try makeApp()
        let bundle = try makeDirectory("Resources/Strings.bundle", in: app)
        try writePlist(
            ["CFBundleIdentifier": "com.example.host.strings", "CFBundlePackageType": "BNDL"],
            to: bundle.appendingPathComponent("Info.plist"))
        XCTAssertNoThrow(try validate(app))
    }

    func testDeclaredResourceBundleWithoutIdentifierStillFails() throws {
        let app = try makeApp()
        let bundle = try makeDirectory("Resources/Assets.bundle", in: app)
        try writePlist(["CFBundlePackageType": "BNDL"], to: bundle.appendingPathComponent("Info.plist"))
        XCTAssertThrowsError(try validate(app))
    }

    // MARK: - Code that must keep its metadata

    func testFrameworkWithoutInfoPlistStillFails() throws {
        let app = try makeApp()
        try makeDirectory("Frameworks/Plain.framework", in: app)
        XCTAssertThrowsError(try validate(app))
    }

    func testAppExtensionWithoutInfoPlistStillFails() throws {
        let app = try makeApp()
        try makeDirectory("PlugIns/Widget.appex", in: app)
        XCTAssertThrowsError(try validate(app))
    }

    func testXPCServiceWithoutInfoPlistStillFails() throws {
        let app = try makeApp()
        try makeDirectory("XPCServices/Worker.xpc", in: app)
        XCTAssertThrowsError(try validate(app))
    }

    func testTestBundleWithoutInfoPlistStillFails() throws {
        let app = try makeApp()
        try makeDirectory("PlugIns/Checks.xctest", in: app)
        XCTAssertThrowsError(try validate(app))
    }

    func testNestedAppWithoutInfoPlistStillFails() throws {
        let app = try makeApp()
        try makeDirectory("Watch/Companion.app", in: app)
        XCTAssertThrowsError(try validate(app))
    }

    // MARK: - Preserved behaviour

    func testDuplicateNestedCodeIdentifiersStillFails() throws {
        let app = try makeApp()
        for name in ["Widget", "WidgetCopy"] {
            let bundle = try makeDirectory("PlugIns/\(name).appex", in: app)
            try writePlist(
                [
                    "CFBundleIdentifier": "com.example.host.shared",
                    "CFBundleExecutable": name,
                ], to: bundle.appendingPathComponent("Info.plist"))
            try Data([0xCF, 0xFA, 0xED, 0xFE]).write(
                to: bundle.appendingPathComponent(name))
        }
        XCTAssertThrowsError(try validate(app))
    }

    func testWellFormedNestedCodeIsAccepted() throws {
        let app = try makeApp()
        let widget = try makeDirectory("PlugIns/Widget.appex", in: app)
        try writePlist(
            [
                "CFBundleIdentifier": "com.example.host.widget",
                "CFBundleExecutable": "Widget",
            ], to: widget.appendingPathComponent("Info.plist"))
        try Data([0xCF, 0xFA, 0xED, 0xFE]).write(to: widget.appendingPathComponent("Widget"))
        let framework = try makeDirectory("Frameworks/Support.framework", in: app)
        try writePlist(
            [
                "CFBundleIdentifier": "com.example.support",
                "CFBundleExecutable": "Support",
            ], to: framework.appendingPathComponent("Info.plist"))
        try Data([0xCF, 0xFA, 0xED, 0xFE]).write(
            to: framework.appendingPathComponent("Support"))
        XCTAssertNoThrow(try validate(app))
    }
}
