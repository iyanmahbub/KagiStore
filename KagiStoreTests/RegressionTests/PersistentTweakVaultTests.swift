//
//  PersistentTweakVaultTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStore

@MainActor
final class PersistentTweakVaultTests: XCTestCase {
    func testAssignmentsPersistAndRemainIsolatedByBundleIdentifier() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakVaultTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("sample.deb")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("known tweak payload".utf8).write(to: source)

        let vault = PerAppTweakVault(root: root.appendingPathComponent("vault"))
        let entry = try vault.add(source, bundleIdentifier: "com.example.first")
        XCTAssertEqual(vault.entries(for: "com.example.first").count, 1)
        XCTAssertTrue(vault.entries(for: "com.example.second").isEmpty)

        let restored = PerAppTweakVault(root: root.appendingPathComponent("vault"))
        XCTAssertEqual(restored.entries(for: "com.example.first"), [entry])
        XCTAssertEqual(restored.verifiedPayloads(for: "com.example.first").count, 1)
        XCTAssertTrue(restored.verifiedPayloads(for: "com.example.second").isEmpty)
    }

    func testEnableDisableAndRemoveAssignment() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakVaultTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("sample.deb")
        try Data("package".utf8).write(to: source)
        let vault = PerAppTweakVault(root: root.appendingPathComponent("vault"))
        let entry = try vault.add(source, bundleIdentifier: "com.example.app")

        try vault.setEnabled(false, entryID: entry.id, bundleIdentifier: "com.example.app")
        XCTAssertTrue(vault.verifiedPayloads(for: "com.example.app").isEmpty)
        try vault.setEnabled(true, entryID: entry.id, bundleIdentifier: "com.example.app")
        XCTAssertEqual(vault.verifiedPayloads(for: "com.example.app").count, 1)

        try vault.remove(entryID: entry.id, bundleIdentifier: "com.example.app")
        XCTAssertTrue(vault.entries(for: "com.example.app").isEmpty)
    }

    func testModifiedPayloadIsNeverReturnedForSigning() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakVaultTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("sample.deb")
        try Data("original".utf8).write(to: source)
        let vaultRoot = root.appendingPathComponent("vault")
        let vault = PerAppTweakVault(root: vaultRoot)
        let entry = try vault.add(source, bundleIdentifier: "com.example.app")
        let stored = vaultRoot.appendingPathComponent(entry.relativePath)
        try Data("tampered".utf8).write(to: stored)
        XCTAssertTrue(vault.verifiedPayloads(for: "com.example.app").isEmpty)
    }

    func testInvalidBundleIdentifierCannotImportOrReadVault() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakVaultTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("sample.deb")
        try Data("payload".utf8).write(to: source)
        let vault = PerAppTweakVault(root: root.appendingPathComponent("vault"))
        XCTAssertThrowsError(try vault.add(source, bundleIdentifier: "not-a-bundle-id"))
        XCTAssertTrue(vault.entries(for: "not-a-bundle-id").isEmpty)
    }

    func testHostCompatibleAppExtensionPersistsAndVerifiesIdentityAndTree() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakVaultAppexTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let extensionBundle = root.appendingPathComponent("Share.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: extensionBundle, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.app.share",
                "CFBundlePackageType": "XPC!",
                "CFBundleExecutable": "Share",
                "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"],
            ],
            format: .xml, options: 0)
        try info.write(to: extensionBundle.appendingPathComponent("Info.plist"))
        try makeMinimalDylibMachO(fileType: 2).write(to: extensionBundle.appendingPathComponent("Share"))

        let vaultRoot = root.appendingPathComponent("vault")
        let vault = PerAppTweakVault(root: vaultRoot)
        let entry = try vault.add(extensionBundle, bundleIdentifier: "com.example.app")
        XCTAssertEqual(entry.kind, "appex")
        XCTAssertEqual(vault.verifiedPayloads(for: "com.example.app").count, 1)
        XCTAssertThrowsError(try vault.add(extensionBundle, bundleIdentifier: "com.example.other"))

        let stored = vaultRoot.appendingPathComponent(entry.relativePath)
        try Data("tampered extension executable".utf8).write(to: stored.appendingPathComponent("Share"))
        XCTAssertTrue(vault.verifiedPayloads(for: "com.example.app").isEmpty)
    }

    func testResourceBundlePersistsAndVerifiesTreeIntegrity() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakVaultBundleTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Locale.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.locale",
                "CFBundlePackageType": "BNDL",
            ],
            format: .xml, options: 0)
        try info.write(to: bundle.appendingPathComponent("Info.plist"))
        try Data("localized resources".utf8).write(
            to: bundle.appendingPathComponent("strings.data"))

        let vaultRoot = root.appendingPathComponent("vault")
        let vault = PerAppTweakVault(root: vaultRoot)
        let entry = try vault.add(bundle, bundleIdentifier: "com.example.app")
        XCTAssertEqual(entry.kind, "bundle")
        XCTAssertEqual(vault.verifiedPayloads(for: "com.example.app").count, 1)

        let stored = vaultRoot.appendingPathComponent(entry.relativePath)
        try Data("tampered resources".utf8).write(to: stored.appendingPathComponent("strings.data"))
        XCTAssertTrue(vault.verifiedPayloads(for: "com.example.app").isEmpty)
    }

    func testFrameworkPersistsWithTreeIntegrityAndSharedAppAssignments() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakVaultFrameworkTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let framework = root.appendingPathComponent("Sample.framework", isDirectory: true)
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleExecutable": "Sample"], format: .xml, options: 0)
        try plist.write(to: framework.appendingPathComponent("Info.plist"))
        try makeMinimalDylibMachO().write(to: framework.appendingPathComponent("Sample"))

        let vaultRoot = root.appendingPathComponent("vault")
        let vault = PerAppTweakVault(root: vaultRoot)
        let first = try vault.add(framework, bundleIdentifier: "com.example.first")
        let second = try vault.add(framework, bundleIdentifier: "com.example.second")
        XCTAssertEqual(first.id, second.id, "Identical frameworks share content storage")
        XCTAssertEqual(vault.verifiedPayloads(for: "com.example.first").count, 1)
        XCTAssertEqual(vault.verifiedPayloads(for: "com.example.second").count, 1)

        try vault.remove(entryID: first.id, bundleIdentifier: "com.example.first")
        XCTAssertTrue(vault.verifiedPayloads(for: "com.example.first").isEmpty)
        XCTAssertEqual(vault.verifiedPayloads(for: "com.example.second").count, 1)

        let storedFramework = vaultRoot.appendingPathComponent(first.relativePath)
        try Data("tampered".utf8).write(to: storedFramework.appendingPathComponent("Sample"))
        XCTAssertTrue(vault.verifiedPayloads(for: "com.example.second").isEmpty)
    }

    func testFrameworkRejectsSymbolicLinks() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakVaultSymlinkTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside")
        try Data("outside".utf8).write(to: outside)
        let framework = root.appendingPathComponent("Unsafe.framework", isDirectory: true)
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: framework.appendingPathComponent("Linked"), withDestinationURL: outside)
        let vault = PerAppTweakVault(root: root.appendingPathComponent("vault"))
        XCTAssertThrowsError(try vault.add(framework, bundleIdentifier: "com.example.app"))
    }
}

private func makeMinimalDylibMachO(fileType: UInt32 = 6) -> Data {
    var data = Data([0xCF, 0xFA, 0xED, 0xFE])
    for value: UInt32 in [0x0100000C, 0, fileType, 0, 0, 0, 0] {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }
    return data
}
