//
//  IPAPackageWorkspaceTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class IPAPackageWorkspaceTests: XCTestCase {
    func testMainExtensionAndFrameworkEditsSurviveRepackAndReinspection() throws {
        let workspace = try makeTemporaryDirectory("IPAPackageWorkspace")
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = try makePackage(at: workspace.appendingPathComponent("source.ipa"))
        let sourceBytes = try Data(contentsOf: source)
        let extracted = try IPAPackageWorkspace.extract(from: source, into: workspace)
        let infoPaths = try IPAPackageWorkspace.infoPlistPaths(in: extracted)
        XCTAssertEqual(infoPaths, [
            "Payload/Demo.app/Frameworks/Kit.framework/Info.plist",
            "Payload/Demo.app/Info.plist",
            "Payload/Demo.app/PlugIns/Widget.appex/Info.plist",
        ])

        let appInfo = extracted.appendingPathComponent("Payload/Demo.app/Info.plist")
        let appDocument = try WorkspacePlistDocument.load(at: appInfo, workspace: workspace)
        try appDocument.replacingLeaf(
            at: [.key("CFBundleDisplayName")], with: .string("Edited Demo"))
            .write(to: appInfo, workspace: workspace)

        let frameworkInfo = extracted.appendingPathComponent(
            "Payload/Demo.app/Frameworks/Kit.framework/Info.plist")
        let frameworkDocument = try WorkspacePlistDocument.load(
            at: frameworkInfo, workspace: workspace)
        try frameworkDocument.replacingLeaf(
            at: [.key("CFBundleDisplayName")], with: .string("Edited Kit"))
            .write(to: frameworkInfo, workspace: workspace)

        let extensionInfo = extracted.appendingPathComponent(
            "Payload/Demo.app/PlugIns/Widget.appex/Info.plist")
        let extensionDocument = try WorkspacePlistDocument.load(
            at: extensionInfo, workspace: workspace)
        try extensionDocument.replacingLeaf(
            at: [.key("CFBundleDisplayName")], with: .string("Edited Widget"))
            .write(to: extensionInfo, workspace: workspace)

        let outputDirectory = workspace.appendingPathComponent("Exports", isDirectory: true)
        let output = outputDirectory.appendingPathComponent("edited.ipa")
        let result = try IPAPackageWorkspace.repack(directory: extracted, to: output)
        XCTAssertEqual(result.displayName, "Edited Demo")
        XCTAssertEqual(result.bundleIdentifier, "com.example.demo")
        XCTAssertTrue(result.hasEmbeddedProfile)
        XCTAssertEqual(result.extensions.map(\.bundleIdentifier), ["com.example.demo.widget"])
        XCTAssertEqual(try Data(contentsOf: source), sourceBytes)

        let archive = try FileBackedZipArchiveReader(contentsOf: output)
        let mainExecutable = try XCTUnwrap(
            archive.entries.first(where: { $0.name == "Payload/Demo.app/Demo" }))
        let extensionExecutable = try XCTUnwrap(archive.entries.first(where: {
            $0.name == "Payload/Demo.app/PlugIns/Widget.appex/Widget"
        }))
        XCTAssertEqual((mainExecutable.externalAttributes >> 16) & 0o111, 0o111)
        XCTAssertEqual((extensionExecutable.externalAttributes >> 16) & 0o111, 0o111)
        XCTAssertEqual(try readString("Payload/Demo.app/Info.plist", from: archive,
                                      key: "CFBundleDisplayName"), "Edited Demo")
        XCTAssertEqual(try readString(
            "Payload/Demo.app/PlugIns/Widget.appex/Info.plist", from: archive,
            key: "CFBundleDisplayName"), "Edited Widget")
        XCTAssertEqual(try plistFormat("Payload/Demo.app/Info.plist", from: archive), .binary)
        XCTAssertEqual(try plistFormat(
            "Payload/Demo.app/PlugIns/Widget.appex/Info.plist", from: archive), .xml)
        XCTAssertEqual(
            try archive.readEntry(
                named: "Payload/Demo.app/embedded.mobileprovision", maximumBytes: 1_024),
            Data("opaque profile fixture".utf8))

        let report = try IPAInspectionService().inspect(output)
        XCTAssertEqual(report.displayName, "Edited Demo")
        XCTAssertEqual(report.bundleIdentifier, "com.example.demo")
        XCTAssertEqual(
            report.extensionInventory.map(\.bundleIdentifier), ["com.example.demo.widget"])
        XCTAssertEqual(
            report.frameworkInventory, ["Payload/Demo.app/Frameworks/Kit.framework"])
        let integrity = IPAPackageIntegrityValidator().validate(output)
        XCTAssertTrue(integrity.archiveMembersVerified)
        XCTAssertNotEqual(integrity.status, .blocked)
        XCTAssertNotNil(integrity.inspection)
    }

    func testInvalidMetadataAndSymlinkFailuresPublishNoOutputAndKeepSource() throws {
        let workspace = try makeTemporaryDirectory("IPAPackageWorkspaceFailure")
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = try makePackage(at: workspace.appendingPathComponent("source.ipa"))
        let original = try Data(contentsOf: source)
        let extracted = try IPAPackageWorkspace.extract(from: source, into: workspace)
        let info = extracted.appendingPathComponent("Payload/Demo.app/Info.plist")
        let document = try WorkspacePlistDocument.load(at: info, workspace: workspace)
        try document.replacingLeaf(
            at: [.key("UIDeviceFamily"), .index(0)], with: .integer(99))
            .write(to: info, workspace: workspace)

        let output = workspace.appendingPathComponent("Exports/invalid.ipa")
        XCTAssertThrowsError(try IPAPackageWorkspace.repack(directory: extracted, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: source), original)

        let invalidIdentityDocument = try WorkspacePlistDocument.load(
            at: info, workspace: workspace)
        try invalidIdentityDocument.replacingLeaf(
            at: [.key("CFBundleIdentifier")], with: .string("com..invalid"))
            .write(to: info, workspace: workspace)
        XCTAssertThrowsError(try IPAPackageWorkspace.repack(directory: extracted, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: source), original)

        let external = workspace.appendingPathComponent("outside.bin")
        try Data("untouched".utf8).write(to: external)
        try FileManager.default.createSymbolicLink(
            at: extracted.appendingPathComponent("Payload/Demo.app/linked"),
            withDestinationURL: external)
        XCTAssertThrowsError(try IPAPackageWorkspace.repack(directory: extracted, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(try Data(contentsOf: external), Data("untouched".utf8))
    }

    func testRepackRejectsExtensionIdentifierOutsideContainingAppNamespace() throws {
        let workspace = try makeTemporaryDirectory("IPAPackageWorkspaceExtensionID")
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = try makePackage(at: workspace.appendingPathComponent("source.ipa"))
        let sourceBytes = try Data(contentsOf: source)
        let extracted = try IPAPackageWorkspace.extract(from: source, into: workspace)
        let extensionInfo = extracted.appendingPathComponent(
            "Payload/Demo.app/PlugIns/Widget.appex/Info.plist")
        let document = try WorkspacePlistDocument.load(at: extensionInfo, workspace: workspace)
        try document.replacingLeaf(
            at: [.key("CFBundleIdentifier")], with: .string("com.other.widget"))
            .write(to: extensionInfo, workspace: workspace)

        let output = workspace.appendingPathComponent("Exports/invalid-extension.ipa")
        XCTAssertThrowsError(try IPAPackageWorkspace.repack(directory: extracted, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
    }

    func testExistingExportIsNeverOverwritten() throws {
        let workspace = try makeTemporaryDirectory("IPAPackageWorkspaceOutput")
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = try makePackage(at: workspace.appendingPathComponent("source.ipa"))
        let extracted = try IPAPackageWorkspace.extract(from: source, into: workspace)
        let outputDirectory = workspace.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: outputDirectory, withIntermediateDirectories: true)
        let output = outputDirectory.appendingPathComponent("existing.ipa")
        let sentinel = Data("keep existing file".utf8)
        try sentinel.write(to: output)

        XCTAssertThrowsError(
            try IPAPackageWorkspace.repack(directory: extracted, to: output)) { error in
            XCTAssertEqual(error as? IPAPackageWorkspace.WorkspaceError, .destinationExists)
        }
        XCTAssertEqual(try Data(contentsOf: output), sentinel)
    }

    private func makePackage(at url: URL) throws -> URL {
        let appInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.demo",
                "CFBundleDisplayName": "Demo",
                "CFBundleName": "Demo",
                "CFBundleExecutable": "Demo",
                "CFBundleShortVersionString": "1.0",
                "CFBundleVersion": "1",
                "MinimumOSVersion": "15.0",
                "UIDeviceFamily": [1, 2],
                "UISupportedDevices": ["iPhone15,2"],
            ], format: .binary, options: 0)
        let frameworkInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.demo.kit",
                "CFBundleDisplayName": "Kit",
                "CFBundleExecutable": "Kit",
                "CFBundleVersion": "1",
            ], format: .xml, options: 0)
        let extensionInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.demo.widget",
                "CFBundleDisplayName": "Widget",
                "CFBundleExecutable": "Widget",
                "CFBundleShortVersionString": "1.0",
                "CFBundleVersion": "1",
                "MinimumOSVersion": "15.0",
            ], format: .xml, options: 0)
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/Demo.app/Info.plist", data: appInfo)
        try writer.addFile(
            path: "Payload/Demo.app/Demo",
            data: Data("main executable".utf8), executable: true)
        try writer.addFile(
            path: "Payload/Demo.app/Frameworks/Kit.framework/Info.plist", data: frameworkInfo)
        try writer.addFile(
            path: "Payload/Demo.app/Frameworks/Kit.framework/Kit",
            data: Data("framework executable".utf8), executable: true)
        try writer.addFile(
            path: "Payload/Demo.app/PlugIns/Widget.appex/Info.plist", data: extensionInfo)
        try writer.addFile(
            path: "Payload/Demo.app/PlugIns/Widget.appex/Widget",
            data: Data("extension executable".utf8), executable: true)
        try writer.addFile(
            path: "Payload/Demo.app/embedded.mobileprovision",
            data: Data("opaque profile fixture".utf8))
        try writer.write(to: url)
        return url
    }

    private func makeTemporaryDirectory(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func readString(
        _ path: String, from archive: FileBackedZipArchiveReader, key: String
    ) throws -> String? {
        let data = try archive.readEntry(named: path, maximumBytes: 8 * 1_024 * 1_024)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                as? [String: Any])
        return plist[key] as? String
    }

    private func plistFormat(
        _ path: String, from archive: FileBackedZipArchiveReader
    ) throws -> PropertyListSerialization.PropertyListFormat {
        let data = try archive.readEntry(named: path, maximumBytes: 8 * 1_024 * 1_024)
        var format = PropertyListSerialization.PropertyListFormat.xml
        _ = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        return format
    }
}
