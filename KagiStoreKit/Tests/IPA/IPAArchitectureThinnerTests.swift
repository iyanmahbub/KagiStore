//
//  IPAArchitectureThinnerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreKit

final class IPAArchitectureThinnerTests: XCTestCase {
    func testThinsEveryUniversalImageAndPreservesInputAndProvisioningProfile() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipa-thinner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let input = root.appendingPathComponent("source.ipa")
        let output = root.appendingPathComponent("thin.ipa")
        let app = root.appendingPathComponent("tree/Payload/Demo.app", isDirectory: true)
        let framework = app.appendingPathComponent("Frameworks/Kit.framework", isDirectory: true)
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        try writeInfoPlist(at: app.appendingPathComponent("Info.plist"))
        try Data("profile bytes retained as untrusted content".utf8)
            .write(to: app.appendingPathComponent("embedded.mobileprovision"))
        let signatureDirectory = app.appendingPathComponent("_CodeSignature", isDirectory: true)
        try FileManager.default.createDirectory(at: signatureDirectory, withIntermediateDirectories: true)
        try Data("stale seal".utf8)
            .write(to: signatureDirectory.appendingPathComponent("CodeResources"))

        let arm64 = thinImage(cpuType: 0x0100_000C)
        let x86_64 = thinImage(cpuType: 0x0100_0007, subtype: 3)
        let universal = try MachOFatImage.reassemble([
            .init(cputype: 0x0100_000C, cpusubtype: 0, align: 0, data: arm64),
            .init(cputype: 0x0100_0007, cpusubtype: 3, align: 0, data: x86_64),
        ])
        try universal.write(to: app.appendingPathComponent("Demo"))
        try universal.write(to: framework.appendingPathComponent("Kit"))
        try makeArchive(from: root.appendingPathComponent("tree"), to: input)
        let originalHash = try fileSHA256(input)

        let report = try await IPAArchitectureThinner().thin(
            inputURL: input, retaining: "arm64", to: output,
            limits: ArchiveExtractionLimits(
                maximumEntryCount: 100, maximumEntryBytes: 1_048_576,
                maximumTotalBytes: 4_194_304, minimumFreeBytes: 0))

        XCTAssertEqual(report.architecture, "arm64")
        XCTAssertEqual(report.inspectedMachOCount, 2)
        XCTAssertEqual(report.changedBinaryCount, 2)
        XCTAssertEqual(report.removedArchitectures, ["x86_64"])
        XCTAssertTrue(report.requiresResigning)
        XCTAssertEqual(report.sourceSHA256, originalHash)
        XCTAssertEqual(try fileSHA256(input), originalHash)
        XCTAssertEqual(report.outputSHA256, try fileSHA256(output))

        let outputArchive = try FileBackedZipArchiveReader(contentsOf: output)
        let executable = try outputArchive.readEntry(named: "Payload/Demo.app/Demo", maximumBytes: 4096)
        XCTAssertEqual(try MachOImage(data: executable).architectureName, "arm64")
        let frameworkExecutable = try outputArchive.readEntry(
            named: "Payload/Demo.app/Frameworks/Kit.framework/Kit", maximumBytes: 4096)
        XCTAssertEqual(try MachOImage(data: frameworkExecutable).architectureName, "arm64")
        XCTAssertEqual(
            try outputArchive.readEntry(
                named: "Payload/Demo.app/embedded.mobileprovision", maximumBytes: 1024),
            Data("profile bytes retained as untrusted content".utf8))
        XCTAssertFalse(outputArchive.entries.contains {
            $0.name.contains("/_CodeSignature/") || $0.name.hasSuffix("/_CodeSignature")
        })
        XCTAssertEqual(try IPAInspector().inspect(contentsOf: output).bundleIdentifier, "org.example.demo")
    }

    func testMissingArchitectureDoesNotPublishOutput() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipa-thinner-missing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("source.ipa")
        let output = root.appendingPathComponent("must-not-exist.ipa")
        let tree = root.appendingPathComponent("tree", isDirectory: true)
        let app = tree.appendingPathComponent("Payload/Demo.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try writeInfoPlist(at: app.appendingPathComponent("Info.plist"))
        try thinImage(cpuType: 0x0100_0007, subtype: 3).write(to: app.appendingPathComponent("Demo"))
        try makeArchive(from: tree, to: input)

        do {
            _ = try await IPAArchitectureThinner().thin(
                inputURL: input, retaining: "arm64", to: output,
                limits: ArchiveExtractionLimits(
                    maximumEntryCount: 100, maximumEntryBytes: 1_048_576,
                    maximumTotalBytes: 4_194_304, minimumFreeBytes: 0))
            XCTFail("A missing slice must not produce a package")
        } catch let error as IPAArchitectureThinner.ThinningError {
            guard case .architectureUnavailable(_, "arm64", ["x86_64"]) = error else {
                return XCTFail("Unexpected thinning error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testAlreadyThinPackageIsCopiedWithoutClaimingResignRequired() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipa-thinner-unchanged-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("source.ipa")
        let output = root.appendingPathComponent("copy.ipa")
        let tree = root.appendingPathComponent("tree", isDirectory: true)
        let app = tree.appendingPathComponent("Payload/Demo.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try writeInfoPlist(at: app.appendingPathComponent("Info.plist"))
        try thinImage(cpuType: 0x0100_000C).write(to: app.appendingPathComponent("Demo"))
        try makeArchive(from: tree, to: input)

        let report = try await IPAArchitectureThinner().thin(
            inputURL: input, retaining: "arm64", to: output,
            limits: ArchiveExtractionLimits(
                maximumEntryCount: 100, maximumEntryBytes: 1_048_576,
                maximumTotalBytes: 4_194_304, minimumFreeBytes: 0))
        XCTAssertEqual(report.changedBinaryCount, 0)
        XCTAssertFalse(report.requiresResigning)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
    }

    func testExistingDestinationIsNeverOverwritten() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipa-thinner-collision-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("source.ipa")
        let output = root.appendingPathComponent("existing.ipa")
        let tree = root.appendingPathComponent("tree", isDirectory: true)
        let app = tree.appendingPathComponent("Payload/Demo.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try writeInfoPlist(at: app.appendingPathComponent("Info.plist"))
        try thinImage(cpuType: 0x0100_000C).write(to: app.appendingPathComponent("Demo"))
        try makeArchive(from: tree, to: input)
        let sentinel = Data("preserve existing".utf8)
        try sentinel.write(to: output)

        do {
            _ = try await IPAArchitectureThinner().thin(
                inputURL: input, retaining: "arm64", to: output,
                limits: ArchiveExtractionLimits(
                    maximumEntryCount: 100, maximumEntryBytes: 1_048_576,
                    maximumTotalBytes: 4_194_304, minimumFreeBytes: 0))
            XCTFail("An existing output must be rejected")
        } catch let error as IPAArchitectureThinner.ThinningError {
            XCTAssertEqual(error, .outputAlreadyExists)
        }
        XCTAssertEqual(try Data(contentsOf: output), sentinel)
    }

    private func writeInfoPlist(at url: URL) throws {
        let plist: [String: Any] = [
            "CFBundleIdentifier": "org.example.demo",
            "CFBundleName": "Demo",
            "CFBundleExecutable": "Demo",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url)
    }

    private func makeArchive(from directory: URL, to archiveURL: URL) throws {
        var writer = ZipArchiveWriter()
        try writer.addDirectory(directory)
        try writer.write(to: archiveURL)
    }

    private func thinImage(cpuType: UInt32, subtype: UInt32 = 0) -> Data {
        var data = Data([0xCF, 0xFA, 0xED, 0xFE]) // MH_MAGIC_64, little-endian
        appendLE(cpuType, to: &data)
        appendLE(subtype, to: &data)
        appendLE(2, to: &data) // MH_EXECUTE
        appendLE(0, to: &data) // ncmds
        appendLE(0, to: &data) // sizeofcmds
        appendLE(0, to: &data) // flags
        appendLE(0, to: &data) // reserved
        return data
    }

    private func appendLE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    private func fileSHA256(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
