//
//  BundleLayoutCompatibilityTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class BundleLayoutCompatibilityTests: XCTestCase {
    func testRootContentsInfoPlistIsExplicitlyUnsupportedInBothPreflightPaths() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Contents/Info.plist",
            data: try infoPlist(identifier: "com.example.macos"))
        let archiveData = try writer.serialized()
        let archive = try ZipArchiveReader(data: archiveData)

        XCTAssertThrowsError(try IPAInspector().inspect(archive)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout("Contents/Info.plist"))
        }
        XCTAssertThrowsError(try IPAInspector().inspect(archiveData)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout("Contents/Info.plist"))
        }
        XCTAssertEqual(
            PreflightCheck.check(archive: archive),
            [.unsupportedBundleLayout("Contents/Info.plist")])

        let url = try writeArchive(archiveData)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(
            PreflightCheck.check(url: url),
            [.unsupportedBundleLayout("Contents/Info.plist")])
        XCTAssertThrowsError(try IPAInspector().inspect(contentsOf: url)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout("Contents/Info.plist"))
        }
    }

    func testPrimaryAppContentsLayoutIsRejected() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Contents/Info.plist",
            data: try infoPlist(identifier: "com.example.macos"))
        let archive = try ZipArchiveReader(data: writer.serialized())

        XCTAssertThrowsError(try IPAInspector().inspect(archive)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout("Payload/Demo.app/Contents/Info.plist"))
        }
        XCTAssertEqual(
            PreflightCheck.check(archive: archive),
            [.unsupportedBundleLayout("Payload/Demo.app/Contents/Info.plist")])
    }

    func testNestedContentsLayoutIsRejected() throws {
        var writer = try makeIOSPackage()
        try writer.addFile(
            path: "Payload/Demo.app/PlugIns/Widget.appex/Contents/Info.plist",
            data: try infoPlist(identifier: "com.example.app.widget"))
        let archive = try ZipArchiveReader(data: writer.serialized())

        XCTAssertThrowsError(try IPAInspector().inspect(archive)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout(
                    "Payload/Demo.app/PlugIns/Widget.appex/Contents/Info.plist"))
        }
        XCTAssertEqual(
            PreflightCheck.check(archive: archive),
            [.unsupportedBundleLayout(
                "Payload/Demo.app/PlugIns/Widget.appex/Contents/Info.plist")])
    }

    func testMixedRootAndContentsInfoPlistsAreReportedTogether() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: try infoPlist(identifier: "com.example.ios", executable: "Demo"))
        try writer.addFile(path: "Payload/Demo.app/Demo", data: Data("binary".utf8))
        try writer.addFile(
            path: "Payload/Demo.app/Contents/Info.plist",
            data: try infoPlist(identifier: "com.example.macos"))
        let archiveData = try writer.serialized()
        let archive = try ZipArchiveReader(data: archiveData)
        let diagnostic =
            "Payload/Demo.app/Info.plist and Payload/Demo.app/Contents/Info.plist"

        XCTAssertThrowsError(try IPAInspector().inspect(archive)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout(diagnostic))
        }
        XCTAssertEqual(
            PreflightCheck.check(archive: archive), [.unsupportedBundleLayout(diagnostic)])

        let url = try writeArchive(archiveData)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(
            PreflightCheck.check(url: url), [.unsupportedBundleLayout(diagnostic)])
    }

    func testAmbiguousRootAppsAreRejectedInsteadOfSelectingAlphabetically() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Alpha.app/Info.plist",
            data: try infoPlist(identifier: "com.example.alpha"))
        try writer.addFile(
            path: "Payload/Beta.app/Info.plist",
            data: try infoPlist(identifier: "com.example.beta"))
        let archiveData = try writer.serialized()
        let archive = try ZipArchiveReader(data: archiveData)
        let diagnostic =
            "multiple root app bundles were found: Payload/Alpha.app/, Payload/Beta.app/"

        XCTAssertThrowsError(try IPAInspector().inspect(archive)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout(diagnostic))
        }
        XCTAssertEqual(
            PreflightCheck.check(archive: archive),
            [.unsupportedBundleLayout(diagnostic)])

        let url = try writeArchive(archiveData)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(
            PreflightCheck.check(url: url), [.unsupportedBundleLayout(diagnostic)])
    }

    func testOrdinaryIOSRootLayoutRemainsSupported() throws {
        let writer = try makeIOSPackage()
        let archiveData = try writer.serialized()
        let archive = try ZipArchiveReader(data: archiveData)

        XCTAssertEqual(try IPAInspector().inspect(archive).bundleIdentifier, "com.example.app")
        XCTAssertEqual(PreflightCheck.check(archive: archive), [])
        let url = try writeArchive(archiveData)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try IPAInspector().inspect(contentsOf: url).bundleIdentifier, "com.example.app")
        XCTAssertEqual(PreflightCheck.check(url: url), [])
    }

    func testNestedBundlePathsAreRecordedAndMissingMetadataIsRejected() throws {
        var writer = try makeIOSPackage()
        let nestedPath = "Payload/Demo.app/PlugIns/Widget.appex/"
        try writer.addFile(path: nestedPath + "Info.plist",
            data: try infoPlist(identifier: "com.example.app.widget", executable: "Widget"))
        let data = try writer.serialized()
        let archive = try ZipArchiveReader(data: data)
        let url = try writeArchive(data)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try IPAInspector().inspect(archive).extensions.first?.relativePath,
            "PlugIns/Widget.appex")
        XCTAssertEqual(try IPAInspector().inspect(contentsOf: url).extensions.first?.relativePath,
            "PlugIns/Widget.appex")

        var missing = try makeIOSPackage()
        try missing.addFile(path: nestedPath + "Widget", data: Data("binary".utf8))
        let missingData = try missing.serialized()
        let missingArchive = try ZipArchiveReader(data: missingData)
        let missingURL = try writeArchive(missingData)
        defer { try? FileManager.default.removeItem(at: missingURL) }
        XCTAssertThrowsError(try IPAInspector().inspect(missingArchive)) { error in
            XCTAssertEqual(error as? IPAInspector.InspectError,
                .malformedExtensionInfoPlist(nestedPath + "Info.plist"))
        }
        XCTAssertThrowsError(try IPAInspector().inspect(contentsOf: missingURL)) { error in
            XCTAssertEqual(error as? IPAInspector.InspectError,
                .malformedExtensionInfoPlist(nestedPath + "Info.plist"))
        }
    }

    func testThinEncryptionDistinguishesAbsentClearAndActiveCommands() throws {
        let absent = try inspectExecutable(thinExecutable())
        XCTAssertEqual(absent.architectures, ["arm64"])
        XCTAssertEqual(absent.isEncrypted, false)
        let clear = try inspectExecutable(thinExecutable(cryptID: 0))
        XCTAssertEqual(clear.isEncrypted, false)
        let active = try inspectExecutable(thinExecutable(cryptID: 1))
        XCTAssertEqual(active.isEncrypted, true)
        let legacy = try inspectExecutable(thinExecutable(cryptID: 1, command: 0x21))
        XCTAssertEqual(legacy.isEncrypted, true)
    }

    func testInspectionReadsThinEncryptionInBothWidthsAndByteOrders() throws {
        for (is64, littleEndian, cpu, architecture) in [
            (false, true, UInt32(12), "armv7"),
            (false, false, UInt32(12), "armv7"),
            (true, false, UInt32(0x0100_000C), "arm64"),
        ] {
            let info = try inspectExecutable(thinExecutable(
                cpuType: cpu, cryptID: 1, is64: is64, littleEndian: littleEndian))
            XCTAssertEqual(info.architectures, [architecture])
            XCTAssertEqual(info.isEncrypted, true)
        }
    }

    func testMalformedThinCommandsLeaveEncryptionUnknown() throws {
        var truncated = thinExecutable(cryptID: 0)
        truncated.removeLast(20)
        let truncatedInfo = try inspectExecutable(truncated)
        XCTAssertEqual(truncatedInfo.architectures, ["arm64"])
        XCTAssertNil(truncatedInfo.isEncrypted)

        for size in [UInt32(8), 16, 28] {
            let malformed = try inspectExecutable(thinExecutable(cryptID: 0, commandSize: size))
            XCTAssertEqual(malformed.architectures, ["arm64"])
            XCTAssertNil(malformed.isEncrypted)
        }
        let invalidLegacy = try inspectExecutable(thinExecutable(cryptID: 0, command: 0x21, commandSize: 24))
        XCTAssertNil(invalidLegacy.isEncrypted)
        var duplicate = thinExecutable(cryptID: 1)
        duplicate.append(contentsOf: thinExecutable(cryptID: 0).suffix(24))
        duplicate[16] = 2
        duplicate[20] = 48
        XCTAssertNil(try inspectExecutable(duplicate).isEncrypted)

        let data = try executablePackage(truncated)
        let url = try writeArchive(data)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(try IPAInspectionService().inspect(url).fairPlayEncrypted)
    }

    func testUniversalEncryptionIsConservativeAcrossAllSlices() throws {
        let x86 = UInt32(0x0100_0007)
        let arm = UInt32(0x0100_000C)
        func fat(_ first: Data, _ second: Data) throws -> Data {
            try MachOFatImage.reassemble([
                .init(cputype: x86, cpusubtype: 3, align: 0, data: first),
                .init(cputype: arm, cpusubtype: 0, align: 0, data: second),
            ])
        }
        let clean = try inspectExecutable(fat(
            thinExecutable(cpuType: x86, subtype: 3), thinExecutable(cpuType: arm, cryptID: 0)))
        XCTAssertEqual(clean.architectures, ["x86_64", "arm64"])
        XCTAssertEqual(clean.isEncrypted, false)
        let active = try inspectExecutable(fat(
            thinExecutable(cpuType: x86, subtype: 3, cryptID: 1), thinExecutable(cpuType: arm)))
        XCTAssertEqual(active.isEncrypted, true)
        var unreadable = thinExecutable(cpuType: arm, cryptID: 0)
        unreadable.removeLast(20)
        let unknown = try inspectExecutable(fat(
            thinExecutable(cpuType: x86, subtype: 3, cryptID: 0), unreadable))
        XCTAssertEqual(unknown.architectures, ["x86_64", "arm64"])
        XCTAssertNil(unknown.isEncrypted)
        let knownActive = try inspectExecutable(fat(
            thinExecutable(cpuType: x86, subtype: 3, cryptID: 1), unreadable))
        XCTAssertEqual(knownActive.isEncrypted, true)
    }

    private func inspectExecutable(_ executable: Data) throws -> AppBundleInfo {
        let package = try executablePackage(executable)
        let inMemory = try IPAInspector().inspect(package)
        let url = try writeArchive(package)
        defer { try? FileManager.default.removeItem(at: url) }
        let fileBacked = try IPAInspector().inspect(contentsOf: url)
        XCTAssertEqual(inMemory.architectures, fileBacked.architectures)
        XCTAssertEqual(inMemory.isEncrypted, fileBacked.isEncrypted)
        return inMemory
    }

    private func executablePackage(_ executable: Data) throws -> Data {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/Demo.app/Info.plist",
            data: try infoPlist(identifier: "com.example.app", executable: "Demo"))
        try writer.addFile(path: "Payload/Demo.app/Demo", data: executable)
        return try writer.serialized()
    }

    private func thinExecutable(
        cpuType: UInt32 = 0x0100_000C, subtype: UInt32 = 0,
        cryptID: UInt32? = nil, command: UInt32? = nil, commandSize: UInt32? = nil,
        is64: Bool = true, littleEndian: Bool = true
    ) -> Data {
        let encryptionCommand = command ?? (is64 ? 0x2C : 0x21)
        let size = commandSize ?? (encryptionCommand == 0x21 ? 20 : 24)
        let headerSize = is64 ? 32 : 28
        var data = Data()
        func append(_ value: UInt32) {
            for index in 0..<4 {
                let shift = (littleEndian ? index : 3 - index) * 8
                data.append(UInt8(truncatingIfNeeded: value >> shift))
            }
        }
        append(is64 ? 0xFEED_FACF : 0xFEED_FACE)
        append(cpuType)
        append(subtype)
        append(2)
        append(cryptID == nil ? 0 : 1)
        append(cryptID == nil ? 0 : size)
        append(0)
        if is64 { append(0) }
        if let cryptID {
            append(encryptionCommand)
            append(size)
            if size >= 12 { append(0) }
            if size >= 16 { append(0) }
            if size >= 20 { append(cryptID) }
            while data.count < headerSize + Int(size) { data.append(0) }
        }
        return data
    }

    private func makeIOSPackage() throws -> ZipArchiveWriter {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: try infoPlist(identifier: "com.example.app", executable: "Demo"))
        try writer.addFile(path: "Payload/Demo.app/Demo", data: Data("binary".utf8))
        return writer
    }

    private func infoPlist(
        identifier: String,
        executable: String? = nil
    ) throws -> Data {
        var values: [String: Any] = ["CFBundleIdentifier": identifier]
        if let executable { values["CFBundleExecutable"] = executable }
        return try PropertyListSerialization.data(
            fromPropertyList: values, format: .xml, options: 0)
    }

    private func writeArchive(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("bundle-layout-\(UUID().uuidString).ipa")
        try data.write(to: url)
        return url
    }
}
