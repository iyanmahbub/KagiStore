// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStoreArchives

final class ZIPAppArchiveMetadataTests: XCTestCase {
    func testZIPIPATipaExtractPayloadMetadata() throws {
        let info = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.selftest",
                "CFBundleName": "SelfTest",
                "CFBundleShortVersionString": "1.2"
            ],
            format: .xml,
            options: 0
        )
        let archiveData = try ZipArchiveService.writeEntries([
            ZipArchiveService.Entry(path: "Payload/SelfTest.app/Info.plist", data: info)
        ], format: .zip64)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiZIPMetadata-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for suffix in ["zip", "ipa", "tipa"] {
            let archive = root.appendingPathComponent("SelfTest.\(suffix)")
            try archiveData.write(to: archive)
            let extracted = root.appendingPathComponent("Extracted-\(suffix)", isDirectory: true)
            try ZipArchiveService.extractArchive(at: archive, to: extracted)
            let manifest = extracted.appendingPathComponent("Payload/SelfTest.app/Info.plist")
            let plist = try PropertyListSerialization.propertyList(
                from: Data(contentsOf: manifest),
                format: nil
            ) as? [String: String]
            XCTAssertEqual(plist?["CFBundleIdentifier"], "com.example.selftest")
            XCTAssertEqual(plist?["CFBundleName"], "SelfTest")
        }
    }
}
