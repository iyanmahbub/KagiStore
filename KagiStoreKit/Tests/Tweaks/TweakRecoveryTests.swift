//
//  TweakRecoveryTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

final class TweakRecoveryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakRecoveryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
    }

    private func makePayloadPackage() throws -> (root: URL, app: URL) {
        let app = root.appendingPathComponent("Payload/Example.app", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(
            at: app.appendingPathComponent("Frameworks/Kagi.dylib", isDirectory: true),
            withIntermediateDirectories: true)
        try manager.createDirectory(
            at: app.appendingPathComponent("PlugIns/Widget.appex", isDirectory: true),
            withIntermediateDirectories: true)
        try manager.createDirectory(
            at: app.appendingPathComponent("Resources/Locale.bundle", isDirectory: true),
            withIntermediateDirectories: true)
        try manager.createDirectory(
            at: app.appendingPathComponent("Caches", isDirectory: true),
            withIntermediateDirectories: true)
        let appInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.app",
                "CFBundleExecutable": "Example",
                "CFBundlePackageType": "APPL",
            ],
            format: .xml, options: 0)
        try appInfo.write(to: app.appendingPathComponent("Info.plist"))
        let extensionInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.app.widget",
                "CFBundleExecutable": "Widget",
                "CFBundlePackageType": "XPC!",
                "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
            ],
            format: .xml, options: 0)
        try extensionInfo.write(to: app.appendingPathComponent("PlugIns/Widget.appex/Info.plist"))
        try Data(repeating: 1, count: 512)
            .write(to: app.appendingPathComponent("Hack.dylib"))
        try Data(repeating: 2, count: 128)
            .write(to: app.appendingPathComponent("Hack.plist"))
        try Data(repeating: 3, count: 64)
            .write(to: app.appendingPathComponent("Package.deb"))
        try Data(repeating: 4, count: 32)
            .write(to: app.appendingPathComponent("Frameworks/Kagi.dylib/Kagi"))
        try Data(repeating: 5, count: 32)
            .write(to: app.appendingPathComponent("PlugIns/Widget.appex/Widget"))
        let resourceBundleInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.locale",
                "CFBundlePackageType": "BNDL",
            ],
            format: .xml, options: 0)
        try resourceBundleInfo.write(
            to: app.appendingPathComponent("Resources/Locale.bundle/Info.plist"))
        try Data(repeating: 6, count: 16)
            .write(to: app.appendingPathComponent("Resources/Locale.bundle/strings"))
        return (root, app)
    }

    func testAppBundleDirectoryFindsThePayloadApp() throws {
        let (root, app) = try makePayloadPackage()
        XCTAssertEqual(TweakRecovery.appBundleDirectory(in: root)?.lastPathComponent, "Example.app")
        let empty = self.root.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertNil(TweakRecovery.appBundleDirectory(in: empty))
        XCTAssertEqual(app.lastPathComponent, "Example.app")
    }

    func testPayloadsAreSortedByKindThenName() throws {
        let (root, app) = try makePayloadPackage()
        let found = try TweakRecovery.payloads(inPackageRoot: root, appDirectory: app)
        XCTAssertEqual(
            found.map(\.name),
            ["Widget.appex", "Locale.bundle", "Package.deb", "Hack.dylib", "Kagi.dylib"])
        XCTAssertEqual(
            found.map(\.kind), [.appex, .bundle, .deb, .dylib, .framework])
    }

    func testFolderIsRelativeToTheAppAndRootIsEmpty() throws {
        let (root, app) = try makePayloadPackage()
        let found = try TweakRecovery.payloads(inPackageRoot: root, appDirectory: app)
        guard let framework = found.first(where: { $0.kind == .framework }),
            let rootDylib = found.first(where: { $0.name == "Hack.dylib" })
        else { return XCTFail("Expected the framework and the root dylib") }
        XCTAssertEqual(framework.folder, "Frameworks")
        XCTAssertEqual(framework.relativePath, "Frameworks/Kagi.dylib")
        XCTAssertEqual(rootDylib.folder, "")
    }

    func testAllValidatedTweakPayloadKindsAreInjectable() throws {
        let (root, app) = try makePayloadPackage()
        let found = try TweakRecovery.payloads(inPackageRoot: root, appDirectory: app)
        let injectable = found.filter(\.isInjectable).map(\.name)
        XCTAssertEqual(injectable, ["Widget.appex", "Locale.bundle", "Package.deb", "Hack.dylib", "Kagi.dylib"])
        XCTAssertTrue(found.first { $0.kind == .appex }?.isInjectable == true)
        XCTAssertTrue(found.first { $0.kind == .bundle }?.isInjectable == true)
    }

    func testFrameworkIsTakenWholeRatherThanDescendingIntoIt() throws {
        let (root, app) = try makePayloadPackage()
        let found = try TweakRecovery.payloads(inPackageRoot: root, appDirectory: app)
        // The framework's own binary is named `Kagi` with no extension, so it would
        // not be reported anyway; the measured tree size is what proves the walk
        // stopped at the framework instead of listing something inside it.
        let framework = found.first { $0.kind == .framework }
        XCTAssertTrue((framework?.byteCount ?? 0) > 0)
    }

    func testSymlinksAreSkipped() throws {
        let (root, app) = try makePayloadPackage()
        let link = app.appendingPathComponent("Linked.dylib")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: app.appendingPathComponent("Hack.dylib"))
        let found = try TweakRecovery.payloads(inPackageRoot: root, appDirectory: app)
        XCTAssertFalse(found.contains { $0.name == "Linked.dylib" })
    }

    func testCopyUniquifiesTheDestination() throws {
        let (root, app) = try makePayloadPackage()
        let found = try TweakRecovery.payloads(inPackageRoot: root, appDirectory: app)
        guard let dylib = found.first(where: { $0.kind == .dylib }) else {
            return XCTFail("Expected a dylib")
        }
        let destination = self.root.appendingPathComponent("Out", isDirectory: true)
        let first = try TweakRecovery.copy(dylib, fromAppDirectory: app, into: destination)
        let second = try TweakRecovery.copy(dylib, fromAppDirectory: app, into: destination)
        XCTAssertEqual(first.lastPathComponent, "Hack.dylib")
        XCTAssertEqual(second.lastPathComponent, "Hack-2.dylib")
        XCTAssertEqual(try Data(contentsOf: second).count, 512)
    }

    func testCopyReportsAMissingPayload() throws {
        let (root, app) = try makePayloadPackage()
        _ = root
        let gone = RecoverableTweak(
            name: "Missing.dylib", kind: .dylib, relativePath: "Missing.dylib",
            byteCount: 1, folder: "")
        XCTAssertThrowsError(
            try TweakRecovery.copy(
                gone, fromAppDirectory: app,
                into: self.root.appendingPathComponent("Out", isDirectory: true))
        ) { error in
            guard case TweakRecoveryError.copyFailed = error else {
                return XCTFail("Expected a copy failure, got \(error)")
            }
        }
    }

    func testErrorDescriptionsAreReadable() {
        XCTAssertEqual(
            TweakRecoveryError.noAppBundle.errorDescription,
            "The package does not contain a Payload/*.app bundle.")
        XCTAssertEqual(TweakRecoveryError.tooManyPayloads(3).errorDescription?.contains("3"), true)
        XCTAssertEqual(
            TweakRecoveryError.unsafePath("../x").errorDescription?.contains("../x"), true)
    }

    func testSizeTextIsFormatted() {
        let payload = RecoverableTweak(
            name: "a.dylib", kind: .dylib, relativePath: "a.dylib", byteCount: 2_048, folder: "")
        XCTAssertFalse(payload.sizeText.isEmpty)
        XCTAssertEqual(TweakRecovery.maximumPayloadBytes, 64 * 1_024 * 1_024)
        XCTAssertEqual(TweakRecovery.maximumPayloads, 200)
    }
}
