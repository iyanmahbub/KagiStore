// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import XCTest
@testable import KagiStoreMachO

final class FairPlayInspectorTests: XCTestCase {
    func testReportsEncryptedSlicesAndSummary() throws {
        let inspector = FairPlayInspector()
        let report = try inspector.inspect(data: Self.makeThin64(cryptID: 1))
        XCTAssertTrue(report.isFairPlayEncrypted)
        XCTAssertEqual(report.encryptedCount, 1)
        XCTAssertEqual(report.slices.count, 1)
        XCTAssertTrue(report.summary.contains("FairPlay"))
    }

    func testTreatsZeroCryptIDAsDecrypted() throws {
        let report = try FairPlayInspector().inspect(data: Self.makeThin64(cryptID: 0))
        XCTAssertFalse(report.isFairPlayEncrypted)
        XCTAssertEqual(report.encryptedCount, 0)
        XCTAssertTrue(report.summary.contains("safe to sign"))
    }

    func testDetectsThin32BitLCEncryptionInfo() throws {
        let report = try FairPlayInspector().inspect(data: Self.makeThin32(cryptID: 7))

        XCTAssertTrue(report.isFairPlayEncrypted)
        XCTAssertEqual(report.slices.first?.cryptID, 7)
        XCTAssertTrue(try TweakDependencyInspector.isFairPlayEncrypted(machOData: Self.makeThin32(cryptID: 7)))
    }

    func testDetectsEncryptedSliceInUniversalFatMachO() throws {
        let data = Self.makeFat([
            Self.makeThin64(cryptID: 0),
            Self.makeThin64(cryptID: 1)
        ])

        let report = try FairPlayInspector().inspect(data: data)

        XCTAssertEqual(report.slices.count, 2)
        XCTAssertEqual(report.encryptedCount, 1)
        XCTAssertTrue(report.isFairPlayEncrypted)
        XCTAssertTrue(try TweakDependencyInspector.isFairPlayEncrypted(machOData: data))
    }

    func testRejectsNonMachOData() {
        XCTAssertThrowsError(try FairPlayInspector().inspect(data: Data(repeating: 0, count: 128)))
    }

    func testReadsBuildVersionMinimumOSAndSDK() throws {
        let report = try TweakDependencyInspector().inspectBuildMetadata(
            machOData: Self.makeBuildVersionSlice()
        )
        XCTAssertEqual(report.first?.architecture, "arm64")
        XCTAssertEqual(report.first?.platform, "iOS")
        XCTAssertEqual(report.first?.minimumOSVersion, "17.2")
        XCTAssertEqual(report.first?.sdkVersion, "18.0")
    }

    func testAssertDecryptedPropagatesEncryption() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("KagiFairPlay-\(UUID().uuidString).app", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let info = ["CFBundleExecutable": "Example"]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: directory.appendingPathComponent("Info.plist"))
        try Self.makeThin64(cryptID: 1).write(to: directory.appendingPathComponent("Example"))

        XCTAssertThrowsError(try FairPlayInspector().assertDecrypted(appBundleURL: directory)) { error in
            guard error is FairPlayInspector.EncryptionDetected else {
                return XCTFail("Expected EncryptionDetected, got \(error)")
            }
        }
    }

    private static func makeThin32(cryptID: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 128)
        writeU32(&bytes, 0, 0xFEEDFACE)
        writeU32(&bytes, 4, 12)
        writeU32(&bytes, 12, 2)
        writeU32(&bytes, 16, 1)
        writeU32(&bytes, 20, 20)
        writeU32(&bytes, 28, 0x00000021)
        writeU32(&bytes, 32, 20)
        writeU32(&bytes, 36, 64)
        writeU32(&bytes, 40, 32)
        writeU32(&bytes, 44, cryptID)
        return Data(bytes)
    }

    private static func makeFat(_ slices: [Data]) -> Data {
        let headerSize = 8 + slices.count * 20
        let totalSize = headerSize + slices.reduce(0) { $0 + $1.count }
        var bytes = [UInt8](repeating: 0, count: totalSize)
        writeU32BE(&bytes, 0, 0xCAFEBABE)
        writeU32BE(&bytes, 4, UInt32(slices.count))
        var sliceOffset = headerSize
        for (index, slice) in slices.enumerated() {
            let entryOffset = 8 + index * 20
            let cpuType = UInt32(slice[4])
                | (UInt32(slice[5]) << 8)
                | (UInt32(slice[6]) << 16)
                | (UInt32(slice[7]) << 24)
            writeU32BE(&bytes, entryOffset, cpuType)
            writeU32BE(&bytes, entryOffset + 4, 0)
            writeU32BE(&bytes, entryOffset + 8, UInt32(sliceOffset))
            writeU32BE(&bytes, entryOffset + 12, UInt32(slice.count))
            writeU32BE(&bytes, entryOffset + 16, 0)
            bytes.replaceSubrange(sliceOffset..<(sliceOffset + slice.count), with: slice)
            sliceOffset += slice.count
        }
        return Data(bytes)
    }

    private static func makeBuildVersionSlice() -> Data {
        var bytes = [UInt8](repeating: 0, count: 56)
        writeU32(&bytes, 0, 0xFEEDFACF)
        writeU32(&bytes, 4, 0x0100000C)
        writeU32(&bytes, 12, 2)
        writeU32(&bytes, 16, 1)
        writeU32(&bytes, 20, 24)
        writeU32(&bytes, 32, 0x00000032)
        writeU32(&bytes, 36, 24)
        writeU32(&bytes, 40, 2)
        writeU32(&bytes, 44, 0x00110200)
        writeU32(&bytes, 48, 0x00120000)
        return Data(bytes)
    }

    static func makeThin64(cryptID: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 512)
        writeU32(&bytes, 0, 0xFEEDFACF)
        writeU32(&bytes, 4, 0x0100000C)
        writeU32(&bytes, 8, 0)
        writeU32(&bytes, 12, 2)
        writeU32(&bytes, 16, 1)
        writeU32(&bytes, 20, 24)
        writeU32(&bytes, 24, 0)
        writeU32(&bytes, 28, 0)
        writeU32(&bytes, 32, 0x0000002C)
        writeU32(&bytes, 36, 24)
        writeU32(&bytes, 40, 256)
        writeU32(&bytes, 44, 128)
        writeU32(&bytes, 48, cryptID)
        writeU32(&bytes, 52, 0)
        return Data(bytes)
    }

    private static func writeU32BE(_ buffer: inout [UInt8], _ offset: Int, _ value: UInt32) {
        buffer[offset] = UInt8((value >> 24) & 0xFF)
        buffer[offset + 1] = UInt8((value >> 16) & 0xFF)
        buffer[offset + 2] = UInt8((value >> 8) & 0xFF)
        buffer[offset + 3] = UInt8(value & 0xFF)
    }

    private static func writeU32(_ buffer: inout [UInt8], _ offset: Int, _ value: UInt32) {
        buffer[offset] = UInt8(value & 0xFF)
        buffer[offset + 1] = UInt8((value >> 8) & 0xFF)
        buffer[offset + 2] = UInt8((value >> 16) & 0xFF)
        buffer[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}

final class AppContainerRuntimeTests: XCTestCase {
    private func makeSandboxRoot() throws -> URL {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("KagiSandboxTest-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func makeGuestBundle(in root: URL, bundleIdentifier: String, name: String) throws -> URL {
        let bundle = root.appendingPathComponent("\(name).app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundleDisplayName": name,
            "CFBundleExecutable": name,
            "CFBundleShortVersionString": "1.2.3",
            "MinimumOSVersion": "17.0"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: bundle.appendingPathComponent("Info.plist"))
        try Data([0xCF, 0xFA, 0xED, 0xFE]).write(to: bundle.appendingPathComponent(name))
        return bundle
    }

    func testInstallRecordsGuestAndReportsCapacity() throws {
        let root = try makeSandboxRoot()
        let bundle = try makeGuestBundle(in: root, bundleIdentifier: "com.example.guest", name: "Guest")
        let loader = AppContainerRuntime(rootDirectory: root.appendingPathComponent("Sandbox", isDirectory: true))

        let guest = try loader.install(appBundleURL: bundle)
        XCTAssertEqual(guest.bundleIdentifier, "com.example.guest")
        XCTAssertTrue(guest.isReady)
        XCTAssertEqual(loader.guests().count, 1)

        let capacity = loader.capacity()
        XCTAssertEqual(capacity.activeGuestCount, 1)
        XCTAssertTrue(capacity.canAcceptAnotherGuest)
        XCTAssertFalse(loader.exceedsFreeAppleIDBudget())
    }

    func testInstallRejectsBundleWithoutExecutable() throws {
        let root = try makeSandboxRoot()
        let bundle = root.appendingPathComponent("Broken.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.broken", "CFBundleExecutable": "Missing"]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: bundle.appendingPathComponent("Info.plist"))

        let loader = AppContainerRuntime(rootDirectory: root.appendingPathComponent("Sandbox", isDirectory: true))
        XCTAssertThrowsError(try loader.install(appBundleURL: bundle))
    }

    func testCloneSuffixRewritesBundleIdentifier() throws {
        let root = try makeSandboxRoot()
        let bundle = try makeGuestBundle(in: root, bundleIdentifier: "com.example.guest", name: "Guest")
        let loader = AppContainerRuntime(rootDirectory: root.appendingPathComponent("Sandbox", isDirectory: true))

        let guest = try loader.install(appBundleURL: bundle, cloneSuffix: "work")
        XCTAssertEqual(guest.clonedBundleIdentifier, "com.example.guest.clone.work")
        XCTAssertEqual(loader.launchBundleIdentifier(for: guest), "com.example.guest.clone.work")
    }

    func testRemoveGuestDeletesContainer() throws {
        let root = try makeSandboxRoot()
        let bundle = try makeGuestBundle(in: root, bundleIdentifier: "com.example.removable", name: "Removable")
        let loader = AppContainerRuntime(rootDirectory: root.appendingPathComponent("Sandbox", isDirectory: true))
        let guest = try loader.install(appBundleURL: bundle)

        XCTAssertEqual(loader.guests().count, 1)
        try loader.removeGuest(id: guest.id)
        XCTAssertTrue(loader.guests().isEmpty)
    }
}
