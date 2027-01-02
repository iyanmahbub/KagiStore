import Foundation
import XCTest
@testable import KagiStore

@MainActor
final class PersistentTweakVaultPortableArchiveTests: XCTestCase {
    func testPortableArchivePreservesPayloadAndDisabledPerAppAssignment() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakVaultPortable-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let source = root.appendingPathComponent("sample.deb")
        try Data("portable tweak payload".utf8).write(to: source)
        let original = PerAppTweakVault(root: root.appendingPathComponent("original"))
        let entry = try original.add(source, bundleIdentifier: "com.example.first")
        try original.add(source, bundleIdentifier: "com.example.second")
        try original.setEnabled(false, entryID: entry.id, bundleIdentifier: "com.example.first")

        let archive = try original.exportPortableArchive()
        let restored = PerAppTweakVault(root: root.appendingPathComponent("restored"))
        try restored.validatePortableArchive(archive)
        try restored.restorePortableArchive(archive)

        XCTAssertTrue(restored.verifiedPayloads(for: "com.example.first").isEmpty)
        XCTAssertEqual(restored.verifiedPayloads(for: "com.example.second").count, 1)
        let firstEntry = try XCTUnwrap(restored.entries(for: "com.example.first").first)
        try restored.setEnabled(true, entryID: firstEntry.id, bundleIdentifier: "com.example.first")
        XCTAssertEqual(restored.verifiedPayloads(for: "com.example.first").count, 1)
    }

    func testPortableArchivePreservesResourceBundleTreeAndRejectsTraversal() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakVaultPortableBundle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Locale.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundlePackageType": "BNDL"],
            format: .xml, options: 0)
        try info.write(to: bundle.appendingPathComponent("Info.plist"))
        try Data("strings".utf8).write(to: bundle.appendingPathComponent("strings.data"))

        let original = PerAppTweakVault(root: root.appendingPathComponent("original"))
        _ = try original.add(bundle, bundleIdentifier: "com.example.app")
        let archive = try original.exportPortableArchive()
        let restored = PerAppTweakVault(root: root.appendingPathComponent("restored"))
        try restored.restorePortableArchive(archive)
        XCTAssertEqual(restored.verifiedPayloads(for: "com.example.app").count, 1)

        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: archive) as? [String: Any])
        var entries = try XCTUnwrap(object["entries"] as? [[String: Any]])
        var files = try XCTUnwrap(entries[0]["files"] as? [[String: Any]])
        files[0]["relativePath"] = "../outside"
        entries[0]["files"] = files
        object["entries"] = entries
        let traversal = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try restored.validatePortableArchive(traversal))
    }

    func testPortableArchiveRejectsCorruptPayloadWithoutChangingExistingManifest() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TweakVaultPortableCorrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let source = root.appendingPathComponent("sample.deb")
        try Data("trusted payload".utf8).write(to: source)
        let vault = PerAppTweakVault(root: root.appendingPathComponent("vault"))
        _ = try vault.add(source, bundleIdentifier: "com.example.app")
        let before = vault.entries(for: "com.example.app")

        XCTAssertThrowsError(try vault.restorePortableArchive(Data("not-json".utf8)))
        XCTAssertEqual(vault.entries(for: "com.example.app"), before)
    }
}
