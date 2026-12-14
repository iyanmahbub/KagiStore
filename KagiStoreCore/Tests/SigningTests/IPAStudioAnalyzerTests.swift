// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import KagiStoreMachO
import XCTest
@testable import Signing

final class IPAStudioAnalyzerTests: XCTestCase {
    func testSizeBreakdownPartitionsAppBundleContents() {
        let entries = [
            ZipArchiveService.Entry(path: "Payload/Demo.app/Demo", data: Data(repeating: 1, count: 100)),
            ZipArchiveService.Entry(
                path: "Payload/Demo.app/Frameworks/Kit.framework/Kit",
                data: Data(repeating: 2, count: 20)
            ),
            ZipArchiveService.Entry(
                path: "Payload/Demo.app/Watch/Watch.app/Watch",
                data: Data(repeating: 3, count: 15)
            ),
            ZipArchiveService.Entry(
                path: "Payload/Demo.app/fr.lproj/Localizable.strings",
                data: Data(repeating: 4, count: 10)
            ),
            ZipArchiveService.Entry(path: "Payload/Demo.app/Assets.car", data: Data(repeating: 5, count: 5)),
            ZipArchiveService.Entry(path: "Payload/Demo.app/Info.plist", data: Data(repeating: 6, count: 2)),
            ZipArchiveService.Entry(path: "Payload/Other.app/Other", data: Data(repeating: 7, count: 50))
        ]

        let size = IPAArchiveSizeBreakdown.measure(
            entries: entries,
            appBundlePath: "Payload/Demo.app",
            executablePath: "Payload/Demo.app/Demo",
            ipaBytes: 500
        )

        XCTAssertEqual(size.ipaBytes, 500)
        XCTAssertEqual(size.appBundleBytes, 152)
        XCTAssertEqual(size.executableBytes, 100)
        XCTAssertEqual(size.frameworkBytes, 20)
        XCTAssertEqual(size.watchAppBytes, 15)
        XCTAssertEqual(size.localizationBytes, 10)
        XCTAssertEqual(size.assetBytes, 5)
        XCTAssertEqual(size.otherBytes, 2)
    }

    func testDiffReportsInfoEntitlementLibraryExtensionAndSizeChanges() {
        let before = report(
            info: ["CFBundleVersion": "1", "CFBundleName": "Demo"],
            entitlements: ["get-task-allow": "true"],
            libraries: ["@rpath/One.dylib"],
            extensions: ["com.example.old"],
            archiveBytes: 100,
            icon: Data([1])
        )
        let after = report(
            info: ["CFBundleVersion": "2", "CFBundleName": "Demo"],
            entitlements: ["get-task-allow": "false", "aps-environment": "development"],
            libraries: ["@rpath/Two.dylib"],
            extensions: ["com.example.new"],
            archiveBytes: 125,
            icon: Data([2])
        )

        let diff = IPAStudioDiffer.compare(before, after)
        XCTAssertEqual(diff.archiveSizeDelta, 25)
        XCTAssertTrue(diff.changes.contains { $0.category == .infoPlist && $0.kind == .modified })
        XCTAssertTrue(diff.changes.contains { $0.category == .entitlement && $0.kind == .added })
        XCTAssertTrue(diff.changes.contains { $0.category == .entitlement && $0.kind == .modified })
        XCTAssertTrue(diff.changes.contains { $0.category == .linkedLibrary && $0.kind == .removed })
        XCTAssertTrue(diff.changes.contains { $0.category == .extensionBundle && $0.kind == .added })
        XCTAssertTrue(diff.changes.contains { $0.category == .appIcon && $0.kind == .modified })
    }

    func testAnalyzerReadsInfoSchemesMinimumOSCryptIDAndExtensions() throws {
        let info = [
            "CFBundleIdentifier": "com.example.demo",
            "CFBundleName": "Demo",
            "CFBundleExecutable": "Demo",
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleIconFiles": ["AppIcon"],
            "MinimumOSVersion": "16.0",
            "UISupportedDevices": ["iPhone", "iPad"],
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["demo", "demo-alt"]]]
        ] as [String: Any]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        let extensionInfo = [
            "CFBundleIdentifier": "com.example.demo.share",
            "CFBundleName": "Demo Share"
        ]
        let extensionData = try PropertyListSerialization.data(
            fromPropertyList: extensionInfo,
            format: .xml,
            options: 0
        )
        let archive = try ZipArchiveService.writeEntries([
            ZipArchiveService.Entry(path: "Payload/Demo.app/Info.plist", data: infoData),
            ZipArchiveService.Entry(path: "Payload/Demo.app/Demo", data: Self.makeInspectableMachO()),
            ZipArchiveService.Entry(path: "Payload/Demo.app/AppIcon@2x.png", data: Data([2])),
            ZipArchiveService.Entry(path: "Payload/Demo.app/AppIcon@3x.png", data: Data([3])),
            ZipArchiveService.Entry(
                path: "Payload/Demo.app/PlugIns/Share.appex/Info.plist",
                data: extensionData
            ),
            ZipArchiveService.Entry(
                path: "Payload/Demo.app/Frameworks/Kit.framework/Kit",
                data: Data(repeating: 0, count: 12)
            )
        ])

        let report = try IPAStudioAnalyzer().analyze(data: archive, fileName: "Demo.ipa")
        XCTAssertEqual(report.bundleIdentifier, "com.example.demo")
        XCTAssertEqual(report.minimumOSVersion, "16.0")
        XCTAssertEqual(report.supportedDevices, ["iPad", "iPhone"])
        XCTAssertEqual(report.urlSchemes, ["demo", "demo-alt"])
        XCTAssertEqual(report.extensionBundleIdentifiers, ["com.example.demo.share"])
        XCTAssertEqual(report.architectures, ["arm64"])
        XCTAssertEqual(report.buildMetadata.first?.minimumOSVersion, "17.2")
        XCTAssertEqual(report.encryptedSliceCount, 1)
        XCTAssertEqual(report.appIconPath, "Payload/Demo.app/AppIcon@3x.png")
        XCTAssertEqual(report.appIconData, Data([3]))
        XCTAssertEqual(report.sizeBreakdown.frameworkBytes, 12)
    }

    private func report(
        info: [String: String],
        entitlements: [String: String],
        libraries: [String],
        extensions: [String],
        archiveBytes: Int64,
        icon: Data? = nil
    ) -> IPAStudioReport {
        IPAStudioReport(
            fileName: "Demo.ipa",
            bundleIdentifier: "com.example.demo",
            displayName: "Demo",
            version: "1",
            minimumOSVersion: "16.0",
            supportedDevices: [],
            urlSchemes: [],
            extensionBundleIdentifiers: extensions,
            architectures: ["arm64"],
            buildMetadata: [],
            encryptedSliceCount: 0,
            linkedLibraries: libraries,
            infoPlistValues: info,
            profileEntitlements: entitlements,
            profileAppGroups: [],
            profileDeviceCount: 0,
            profileExpirationDate: nil,
            appIconPath: icon == nil ? nil : "AppIcon.png",
            appIconData: icon,
            sizeBreakdown: IPAArchiveSizeBreakdown(
                ipaBytes: archiveBytes,
                appBundleBytes: archiveBytes,
                executableBytes: 0,
                frameworkBytes: 0,
                watchAppBytes: 0,
                localizationBytes: 0,
                assetBytes: 0,
                otherBytes: archiveBytes
            )
        )
    }

    private static func makeInspectableMachO() -> Data {
        var bytes = [UInt8](repeating: 0, count: 80)
        writeU32(&bytes, 0, 0xFEEDFACF)
        writeU32(&bytes, 4, 0x0100000C)
        writeU32(&bytes, 12, 2)
        writeU32(&bytes, 16, 2)
        writeU32(&bytes, 20, 48)
        writeU32(&bytes, 32, 0x0000002C)
        writeU32(&bytes, 36, 24)
        writeU32(&bytes, 40, 256)
        writeU32(&bytes, 44, 128)
        writeU32(&bytes, 48, 1)
        writeU32(&bytes, 56, 0x00000032)
        writeU32(&bytes, 60, 24)
        writeU32(&bytes, 64, 2)
        writeU32(&bytes, 68, 0x00110200)
        writeU32(&bytes, 72, 0x00120000)
        return Data(bytes)
    }

    private static func writeU32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}
