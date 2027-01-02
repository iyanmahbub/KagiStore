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
