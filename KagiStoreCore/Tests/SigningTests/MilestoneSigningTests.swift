// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import XCTest
@testable import KagiStoreMachO
@testable import Signing

final class MilestoneSigningTests: XCTestCase {
    func testAppClonerPlansUniqueBatchSuffixesWithinRequestedLimit() throws {
        let plans = try AppCloner().batchPlans(
            originalBundleIdentifier: "com.example.app",
            baseSuffix: "Work Profile",
            count: 4,
            existingSuffixes: ["work-profile-1", "work-profile-3"]
        )
        XCTAssertEqual(plans.map(\.suffix), ["work-profile-2", "work-profile-4", "work-profile-5", "work-profile-6"])
        XCTAssertTrue(plans.allSatisfy { $0.cloneBundleIdentifier.hasPrefix("com.example.app.clone.") })
        XCTAssertThrowsError(try AppCloner().batchPlans(
            originalBundleIdentifier: "com.example.app",
            baseSuffix: "copy",
            count: 0
        ))
        XCTAssertThrowsError(try AppCloner().batchPlans(
            originalBundleIdentifier: "com.example.app",
            baseSuffix: "copy",
            count: 21
        ))
    }

    func testEntitlementPresetsOnlyUseSelectedProfileValues() throws {
        let profile = [
            "Entitlements": [
                "aps-environment": "development",
                "com.apple.developer.associated-domains": ["applinks:example.test"],
                "com.apple.security.application-groups": ["group.com.example.app"]
            ]
        ]
        let profileData = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
        let xml = try XCTUnwrap(SigningEntitlementPreset.pushNotifications.makeXML(
            profileData: profileData,
            selectedAppGroups: []
        ))
        let result = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(xml.utf8),
            format: nil
        ) as? [String: Any])
        XCTAssertEqual(result["aps-environment"] as? String, "development")
        XCTAssertNil(result["com.apple.developer.associated-domains"])
        XCTAssertThrowsError(try SigningEntitlementPreset.appGroups.makeXML(
            profileData: profileData,
            selectedAppGroups: []
        ))
        XCTAssertEqual(try SigningEntitlementPreset.profileDefaults.makeXML(profileData: Data(), selectedAppGroups: []), "")
    }

    func testMemoryAndJITPresetsAreFilteredToProfileAuthorizedClaims() throws {
        let profile = [
            "Entitlements": [
                "com.apple.developer.kernel.increased-memory-limit": true,
                "get-task-allow": true,
                "com.apple.security.network.client": true,
                "com.apple.security.network.server": false
            ]
        ]
        let profileData = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
        let available = SigningEntitlementPreset.available(profileData: profileData, selectedAppGroups: [])
        XCTAssertTrue(available.contains(.increasedMemoryLimit))
        XCTAssertTrue(available.contains(.jitAndNetworkTools))
        XCTAssertFalse(available.contains(.associatedDomains))

        let xml = try XCTUnwrap(SigningEntitlementPreset.jitAndNetworkTools.makeXML(
            profileData: profileData,
            selectedAppGroups: []
        ))
        let values = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(xml.utf8),
            format: nil
        ) as? [String: Any])
        XCTAssertEqual(values["get-task-allow"] as? Bool, true)
        XCTAssertEqual(values["com.apple.security.network.client"] as? Bool, true)
        XCTAssertNil(values["com.apple.developer.kernel.increased-memory-limit"])
    }

    func testMinimumOSOverrideUpdatesPlistAndMachOLoadCommand() throws {
        let bundleURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiMinimumOS-\(UUID().uuidString).app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: bundleURL) }
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.app",
            "CFBundleExecutable": "Example",
            "MinimumOSVersion": "18.0"
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: bundleURL.appendingPathComponent("Info.plist"))
        try Self.makeBuildVersionMachO().write(to: bundleURL.appendingPathComponent("Example"))

        try CertificateSigningService.applyBundleCustomizations(
            to: bundleURL,
            configuration: SigningConfiguration(minimumOSVersionOverride: "15.4.2")
        )

        let updatedInfo = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: bundleURL.appendingPathComponent("Info.plist")),
            format: nil
        ) as? [String: Any]
        let updatedExecutable = try Data(contentsOf: bundleURL.appendingPathComponent("Example"))
        XCTAssertEqual(updatedInfo?["MinimumOSVersion"] as? String, "15.4.2")
        XCTAssertEqual(Self.readUInt32LE(updatedExecutable, 44), 0x000F0402)
    }

    func testMinimumOSPatcherRejectsUnrepresentableVersions() {
        XCTAssertThrowsError(try TweakDependencyInspector.patchMinimumOSVersion(
            in: Self.makeBuildVersionMachO(),
            version: "15.300"
        ))
    }

    private static func makeBuildVersionMachO() -> Data {
        var bytes = [UInt8](repeating: 0, count: 128)
        writeUInt32LE(&bytes, 0, 0xFEEDFACF)
        writeUInt32LE(&bytes, 4, 0x0100000C)
        writeUInt32LE(&bytes, 12, 2)
        writeUInt32LE(&bytes, 16, 1)
        writeUInt32LE(&bytes, 20, 24)
        writeUInt32LE(&bytes, 32, 0x00000032)
        writeUInt32LE(&bytes, 36, 24)
        writeUInt32LE(&bytes, 40, 2)
        writeUInt32LE(&bytes, 44, 0x00120000)
        writeUInt32LE(&bytes, 48, 0x001A0000)
        return Data(bytes)
    }

    private static func readUInt32LE(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func writeUInt32LE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}
