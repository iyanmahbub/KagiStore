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
        let changeBaseline = try IPAPackageWorkspace.snapshot(of: extracted)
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

        let metadataChanges = try IPAPackageWorkspace.changes(
            from: changeBaseline, in: extracted)
        XCTAssertEqual(metadataChanges.count, 3)
        XCTAssertTrue(metadataChanges.allSatisfy { $0.kind == .replaced && $0.signingSensitive })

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

    func testResourceEditingReviewAndRepackPreserveSource() throws {
        let workspace = try makeTemporaryDirectory("IPAPackageResourceEditing")
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = try makePackage(at: workspace.appendingPathComponent("source.ipa"))
        let originalArchiveBytes = try Data(contentsOf: source)
        let package = try IPAPackageWorkspace.extract(from: source, into: workspace)
        let appDirectory = package.appendingPathComponent("Payload/Demo.app", isDirectory: true)
        let baseline = try IPAPackageWorkspace.snapshot(of: package)

        let appFiles = try IPAPackageWorkspace.files(in: package, relativeDirectory: "Payload/Demo.app")
        XCTAssertTrue(appFiles.contains(where: { $0.name == "Demo" && $0.isExecutable && $0.isProtected }))
        XCTAssertTrue(appFiles.contains(where: { $0.name == "Info.plist" && $0.isProtected }))
        XCTAssertTrue(appFiles.contains(where: { $0.name == "Readme.txt" && !$0.isProtected }))

        let renamedPath = "Payload/Demo.app/Notes.txt"
        try IPAPackageWorkspace.renameFile(
            at: "Payload/Demo.app/Readme.txt", to: renamedPath, in: package)
        var changes = try IPAPackageWorkspace.changes(from: baseline, in: package)
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes[0].kind, .renamed)
        XCTAssertEqual(changes[0].previousPath, "Payload/Demo.app/Readme.txt")
        XCTAssertTrue(changes[0].requiresResigning)

        let replacement = workspace.appendingPathComponent("replacement.txt")
        try Data("replacement resource".utf8).write(to: replacement)
        try IPAPackageWorkspace.copyFile(from: replacement, to: renamedPath, in: package, replacing: true)
        changes = try IPAPackageWorkspace.changes(from: baseline, in: package)
        XCTAssertEqual(Set(changes.map(\.kind)), Set([.removed, .added]))
        XCTAssertTrue(changes.contains(where: { $0.path == "Payload/Demo.app/Notes.txt" && $0.kind == .added }))
        XCTAssertTrue(changes.contains(where: { $0.path == "Payload/Demo.app/Readme.txt" && $0.kind == .removed }))

        let newResource = "Payload/Demo.app/NewResource.txt"
        try IPAPackageWorkspace.copyFile(from: replacement, to: newResource, in: package)
        changes = try IPAPackageWorkspace.changes(from: baseline, in: package)
        XCTAssertEqual(changes.filter { $0.kind == .added }.count, 2)
        XCTAssertEqual(changes.filter { $0.kind == .removed }.count, 1)
        XCTAssertThrowsError(try IPAPackageWorkspace.copyFile(
            from: replacement, to: "Payload/Demo.app/Info.plist", in: package, replacing: true))
        XCTAssertThrowsError(try IPAPackageWorkspace.copyFile(
            from: replacement, to: "Payload/Demo.app/custom.entitlements", in: package))
        XCTAssertThrowsError(try IPAPackageWorkspace.removeFile(
            at: "Payload/Demo.app/embedded.mobileprovision", in: package))
        XCTAssertThrowsError(try IPAPackageWorkspace.copyFile(
            from: replacement, to: "../outside.txt", in: package))
        let binaryPayload = workspace.appendingPathComponent("helper.bin")
        try Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]).write(to: binaryPayload)
        XCTAssertThrowsError(try IPAPackageWorkspace.copyFile(
            from: binaryPayload, to: "Payload/Demo.app/helper.bin", in: package))
        XCTAssertThrowsError(try IPAPackageWorkspace.renameFile(
            at: "Payload/Demo.app/Demo", to: "Payload/Demo.app/renamed-executable", in: package))

        try IPAPackageWorkspace.removeFile(at: newResource, in: package)
        changes = try IPAPackageWorkspace.changes(from: baseline, in: package)
        XCTAssertEqual(changes.filter { $0.kind == .added }.count, 1)
        XCTAssertEqual(changes.filter { $0.kind == .removed }.count, 1)
        XCTAssertEqual(try Data(contentsOf: source), originalArchiveBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: appDirectory.appendingPathComponent("Notes.txt").path))

        let output = workspace.appendingPathComponent("Exports/resources-edited.ipa")
        let result = try IPAPackageWorkspace.repack(directory: package, to: output)
        XCTAssertEqual(result.displayName, "Demo")
        let integrity = IPAPackageIntegrityValidator().validate(output)
        XCTAssertTrue(integrity.archiveMembersVerified)
        XCTAssertNotNil(integrity.inspection)
        XCTAssertEqual(try Data(contentsOf: source), originalArchiveBytes)
    }

    func testFailedReplacementRollsBackOriginalResource() throws {
        let workspace = try makeTemporaryDirectory("IPAPackageReplacementRollback")
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = try makePackage(at: workspace.appendingPathComponent("source.ipa"))
        let sourceBytes = try Data(contentsOf: source)
        let package = try IPAPackageWorkspace.extract(from: source, into: workspace)
        let info = package.appendingPathComponent("Payload/Demo.app/Info.plist")
        let document = try WorkspacePlistDocument.load(at: info, workspace: workspace)
        try document.replacingLeaf(
            at: [.key("UIDeviceFamily"), .index(0)], with: .integer(99))
            .write(to: info, workspace: workspace)

        let originalResource = Data("original resource".utf8)
        let incoming = workspace.appendingPathComponent("incoming.txt")
        try Data("new replacement".utf8).write(to: incoming)
        XCTAssertThrowsError(try IPAPackageWorkspace.copyFile(
            from: incoming,
            to: "Payload/Demo.app/Readme.txt",
            in: package,
            replacing: true))
        XCTAssertEqual(
            try Data(contentsOf: package.appendingPathComponent("Payload/Demo.app/Readme.txt")),
            originalResource)
        XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
    }

    func testCancelledExtractionDoesNotPublishWorkspace() throws {
        let workspace = try makeTemporaryDirectory("IPAPackageCancelledExtract")
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = try makePackage(at: workspace.appendingPathComponent("source.ipa"))
        let control = ArchiveExtractionControl()
        control.cancel()
        XCTAssertThrowsError(try IPAPackageWorkspace.extract(
            from: source, into: workspace, control: control))
        let publishedWorkspaces = try FileManager.default.contentsOfDirectory(
            at: workspace, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("IPA-Edit-") }
        XCTAssertTrue(publishedWorkspaces.isEmpty)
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
        try writer.addFile(
            path: "Payload/Demo.app/Readme.txt",
            data: Data("original resource".utf8))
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
