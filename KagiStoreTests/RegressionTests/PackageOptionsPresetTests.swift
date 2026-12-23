//
//  PackageOptionsPresetTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class PackageOptionsPresetTests: XCTestCase {
    func testPresetPersistsAndRestoresOnlyReusableNonFileOptions() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { removeDefaults(defaults, suiteName: suiteName) }
        let store = PackageOptionsStore(defaults: defaults)
        store.options.displayName = "Preset app"
        store.options.iconPNG = Data([0x89, 0x50, 0x4E, 0x47])
        store.injectionOptions = InjectionOptions(
            loadPath: .rpath,
            folder: .root,
            injectIntoExtensions: true,
            removeLoadCommands: ["@rpath/old.dylib"])
        store.selectedAppGroups = ["group.org.example.shared"]
        store.addInjection(URL(fileURLWithPath: "/tmp/session-only.dylib"))
        try store.setEntitlementOverrides(["com.example.request": "requested"])

        try store.savePreset(named: "  Reviewed app  ")

        let preset = try XCTUnwrap(store.presets.first)
        XCTAssertEqual(preset.name, "Reviewed app")
        XCTAssertEqual(preset.options.displayName, "Preset app")
        XCTAssertNil(preset.options.iconPNG)
        XCTAssertEqual(preset.appGroups, ["group.org.example.shared"])
        XCTAssertNotNil(preset.entitlementOverrides)

        store.options.displayName = "Changed"
        store.injectionOptions = InjectionOptions()
        store.selectedAppGroups = []
        try store.setEntitlementOverrides([:])
        try store.applyPreset(preset.id)

        XCTAssertEqual(store.options.displayName, "Preset app")
        XCTAssertEqual(store.options.iconPNG, Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(store.injectionOptions.loadPath, .rpath)
        XCTAssertEqual(store.injectionOptions.folder, .root)
        XCTAssertTrue(store.injectionOptions.injectIntoExtensions)
        XCTAssertEqual(store.injectionOptions.removeLoadCommands, ["@rpath/old.dylib"])
        XCTAssertEqual(store.selectedAppGroups, ["group.org.example.shared"])
        XCTAssertEqual(
            store.entitlementOverrideValues["com.example.request"] as? String,
            "requested")
        XCTAssertEqual(store.injections.map(\.lastPathComponent), ["session-only.dylib"])

        let restored = PackageOptionsStore(defaults: defaults)
        XCTAssertEqual(restored.presets, store.presets)
        XCTAssertEqual(restored.options.displayName, "Preset app")
        XCTAssertTrue(restored.injections.isEmpty)

        let (legacyDefaults, legacySuite) = makeDefaults()
        defer { removeDefaults(legacyDefaults, suiteName: legacySuite) }
        let legacyPreset = LegacyPresetFixture(
            id: UUID(),
            name: "Older preset",
            options: PackageEditOptions(displayName: "Legacy"),
            appGroups: [])
        let legacyData = try JSONEncoder().encode(
            LegacySavedFixture(
                options: PackageEditOptions(displayName: "Migrated settings"),
                presets: [legacyPreset]))
        legacyDefaults.set(legacyData, forKey: "package-options")
        let migrated = PackageOptionsStore(defaults: legacyDefaults)
        XCTAssertEqual(migrated.options.displayName, "Migrated settings")
        XCTAssertEqual(migrated.presets.first?.injectionOptions, InjectionOptions())

        let malformedData = try JSONEncoder().encode(
            MalformedPresetsFixture(
                options: PackageEditOptions(displayName: "Keep active settings"),
                presets: ["not a preset object"]))
        legacyDefaults.set(malformedData, forKey: "package-options")
        let recovered = PackageOptionsStore(defaults: legacyDefaults)
        XCTAssertEqual(recovered.options.displayName, "Keep active settings")
        XCTAssertTrue(recovered.presets.isEmpty)
    }

    func testPresetNamesAreBoundedAndPresetCountIsLimited() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { removeDefaults(defaults, suiteName: suiteName) }
        let store = PackageOptionsStore(defaults: defaults)

        XCTAssertThrowsError(try store.savePreset(named: " \n "))
        XCTAssertThrowsError(try store.savePreset(named: String(repeating: "x", count: 49)))
        for index in 0..<12 {
            try store.savePreset(named: "Preset \(index)")
        }
        XCTAssertEqual(store.presets.count, 12)
        XCTAssertThrowsError(try store.savePreset(named: "One too many"))
        XCTAssertEqual(store.presets.count, 12)

        var oversizedOptions = store.options
        oversizedOptions.displayNameOverrides = [
            "en": String(repeating: "x", count: 8 * 1_024 * 1_024)
        ]
        store.options = oversizedOptions
        XCTAssertThrowsError(try store.savePreset(named: "Over storage budget"))
        XCTAssertEqual(store.presets.count, 12)
    }

    func testPresetRejectsMalformedEntitlementsAndOversizedMetadata() {
        let malformedEntitlements = PackageOptionsPreset(
            name: "Invalid request",
            options: PackageEditOptions(),
            appGroups: [],
            entitlementOverrides: Data("not a plist".utf8))
        XCTAssertFalse(malformedEntitlements.isValid)

        let oversizedOptions = PackageEditOptions(
            infoPlistOverrides: Data(repeating: 0, count: 1_048_577))
        let oversizedPreset = PackageOptionsPreset(
            name: "Oversized",
            options: oversizedOptions,
            appGroups: [],
            entitlementOverrides: nil)
        XCTAssertFalse(oversizedPreset.isValid)
    }

    func testPresetUpdateKeepsItsIdentityAndDeleteIsExplicit() throws {
        let (defaults, suiteName) = makeDefaults()
        defer { removeDefaults(defaults, suiteName: suiteName) }
        let store = PackageOptionsStore(defaults: defaults)
        store.options.displayName = "First"
        try store.savePreset(named: "Same name")
        let originalID = try XCTUnwrap(store.presets.first?.id)
        store.options.displayName = "Second"

        try store.savePreset(named: "same NAME")

        XCTAssertEqual(store.presets.count, 1)
        XCTAssertEqual(store.presets[0].id, originalID)
        XCTAssertEqual(store.presets[0].options.displayName, "Second")
        try store.deletePreset(originalID)
        XCTAssertTrue(store.presets.isEmpty)
        XCTAssertThrowsError(try store.deletePreset(originalID))
    }

    private struct LegacyPresetFixture: Encodable {
        let id: UUID
        let name: String
        let options: PackageEditOptions
        let appGroups: Set<String>
    }

    private struct LegacySavedFixture: Encodable {
        let options: PackageEditOptions
        let presets: [LegacyPresetFixture]
    }

    private struct MalformedPresetsFixture: Encodable {
        let options: PackageEditOptions
        let presets: [String]
    }

    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "PackageOptionsPresetTests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suiteName)!, suiteName)
    }

    private func removeDefaults(_ defaults: UserDefaults, suiteName: String) {
        defaults.removePersistentDomain(forName: suiteName)
    }
}
