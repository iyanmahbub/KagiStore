// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import Storage
import XCTest
@testable import KagiStoreMachO

final class MachOEngineTests: XCTestCase {
    func testMachOInspectionInjectionAndJailbreakPathRewriting() throws {
        let initialMachO = Self.makeMachODylibWithLoadCommand(
            installName: "/Library/MobileSubstrate/DynamicLibraries/DemoTweak.dylib",
            linkedPath: "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
        )
        let inspector = TweakDependencyInspector()
        let initialReport = try inspector.inspect(machOData: initialMachO)

        XCTAssertEqual(initialReport.architectures, ["arm64"])
        XCTAssertEqual(initialReport.installName, "/Library/MobileSubstrate/DynamicLibraries/DemoTweak.dylib")
        XCTAssertEqual(initialReport.linkedLibraries, ["/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"])
        XCTAssertTrue(initialReport.requiresSubstrateLoader)

        // Rewrite jailbreak path to @rpath/CydiaSubstrate.framework/CydiaSubstrate
        let rewritten = try TweakDependencyInspector.rewriteDylibPaths(in: initialMachO) { path in
            TweakLibraryService.rewriteJailbreakDylibPath(path)
        }
        let withRpath = try TweakDependencyInspector.ensureRpath(in: rewritten, rpath: "@executable_path/Frameworks")
        let withInjected = try TweakDependencyInspector.injectLoadDylib(into: withRpath, installPath: "@rpath/ExtraHelper.dylib")

        let updatedReport = try inspector.inspect(machOData: withInjected)
        XCTAssertEqual(
            updatedReport.linkedLibraries,
            ["@rpath/CydiaSubstrate.framework/CydiaSubstrate", "@rpath/ExtraHelper.dylib"]
        )
        XCTAssertEqual(updatedReport.rpaths, ["@executable_path/Frameworks"])
    }

    func testDebianPackageUnpackerExtractsArAndZstdDataTar() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("KagiDebTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        let controlTar = Self.makeSingleFileTar(
            filePath: "control",
            content: Data("Package: com.example.demotweak\nName: DemoTweak\nDepends: mobilesubstrate\n".utf8)
        )
        let dylibBytes = Self.makeMachODylibWithLoadCommand(
            installName: "@rpath/DemoTweak.dylib",
            linkedPath: "/var/jb/usr/lib/libsubstrate.dylib"
        )
        let dataTar = Self.makeSingleFileTar(
            filePath: "var/jb/Library/MobileSubstrate/DynamicLibraries/DemoTweak.dylib",
            content: dylibBytes
        )
        let dataTarZst = Self.wrapInRawZstdFrame(dataTar)

        let debBytes = Self.makeArArchive([
            ("debian-binary", Data("2.0\n".utf8)),
            ("control.tar", controlTar),
            ("data.tar.zst", dataTarZst)
        ])

        let unpacked = try DebianPackageUnpacker.unpack(debData: debBytes, to: tempDir, fileManager: fm)
        XCTAssertEqual(unpacked.controlFields["name"], "DemoTweak")
        XCTAssertEqual(unpacked.controlFields["package"], "com.example.demotweak")

        let extractedDylib = tempDir.appendingPathComponent("var/jb/Library/MobileSubstrate/DynamicLibraries/DemoTweak.dylib")
        XCTAssertTrue(fm.fileExists(atPath: extractedDylib.path))

        // Test TweakLibraryService injection into a staged .app bundle with ElleKit CydiaSubstrate.framework
        let appDir = tempDir.appendingPathComponent("Host.app", isDirectory: true)
        try fm.createDirectory(at: appDir, withIntermediateDirectories: true)
        let hostInfo: [String: Any] = ["CFBundleIdentifier": "com.example.host", "CFBundleExecutable": "Host"]
        try PropertyListSerialization.data(fromPropertyList: hostInfo, format: .xml, options: 0)
            .write(to: appDir.appendingPathComponent("Info.plist"))
        try Self.makeMachODylibWithLoadCommand(installName: nil, linkedPath: "/usr/lib/libSystem.B.dylib")
            .write(to: appDir.appendingPathComponent("Host"))

        // Create mock ElleKit CydiaSubstrate.framework
        let ellekitFramework = tempDir.appendingPathComponent("ElleKitSource/CydiaSubstrate.framework", isDirectory: true)
        try fm.createDirectory(at: ellekitFramework, withIntermediateDirectories: true)
        try Self.makeMachODylibWithLoadCommand(installName: "@rpath/CydiaSubstrate.framework/CydiaSubstrate", linkedPath: "/usr/lib/libSystem.B.dylib")
            .write(to: ellekitFramework.appendingPathComponent("CydiaSubstrate"))

        let debFileURL = tempDir.appendingPathComponent("DemoTweak.deb")
        try debBytes.write(to: debFileURL)

        let service = TweakLibraryService(substrateFrameworkSourceURL: ellekitFramework)
        let tweakItem = TweakItem(name: "DemoTweak", fileURL: debFileURL, isEnabled: true)
        let injectedNames = try service.injectIntoAppBundle([tweakItem], at: appDir)
        XCTAssertEqual(injectedNames, ["DemoTweak.dylib"])
        XCTAssertTrue(fm.fileExists(atPath: appDir.appendingPathComponent("Frameworks/CydiaSubstrate.framework/CydiaSubstrate").path))

        let hostReport = try TweakDependencyInspector().inspect(binaryURL: appDir.appendingPathComponent("Host"))
        XCTAssertTrue(hostReport.linkedLibraries.contains("@rpath/CydiaSubstrate.framework/CydiaSubstrate"))
        XCTAssertTrue(hostReport.linkedLibraries.contains("@rpath/DemoTweak.dylib"))
    }

    func testInjectionFailsWhenRequiredRpathCannotBeAdded() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("KagiRpathFailure-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let appURL = root.appendingPathComponent("Host.app", isDirectory: true)
        try fileManager.createDirectory(at: appURL, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.host", "CFBundleExecutable": "Host"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: appURL.appendingPathComponent("Info.plist"))
        try Self.makeMachOWithExistingLoadAndLimitedHeaderPadding("@rpath/a.dylib")
            .write(to: appURL.appendingPathComponent("Host"))

        let tweakURL = root.appendingPathComponent("a.dylib")
        try Self.makeMachODylibWithLoadCommand(installName: nil, linkedPath: "/usr/lib/libSystem.B.dylib")
            .write(to: tweakURL)
        let tweak = TweakItem(name: "A", fileURL: tweakURL, isEnabled: true)

        XCTAssertThrowsError(try TweakLibraryService().injectIntoAppBundle([tweak], at: appURL)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Insufficient Mach-O header padding to add LC_RPATH"))
        }
    }

    func testIPATweakExtractorExtractsEmbeddedDylibsIntoVault() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("KagiIPAExtract-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        let stage = tempDir.appendingPathComponent("stage", isDirectory: true)
        let appURL = stage.appendingPathComponent("Payload/Modded.app", isDirectory: true)
        let fwDir = appURL.appendingPathComponent("Frameworks", isDirectory: true)
        try fm.createDirectory(at: fwDir, withIntermediateDirectories: true)

        let info: [String: Any] = ["CFBundleIdentifier": "com.example.modded", "CFBundleExecutable": "Modded"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: appURL.appendingPathComponent("Info.plist"))
        try Self.makeMachODylibWithLoadCommand(installName: nil, linkedPath: "@rpath/SponsorSkip.dylib")
            .write(to: appURL.appendingPathComponent("Modded"))
        try Self.makeMachODylibWithLoadCommand(installName: "@rpath/SponsorSkip.dylib", linkedPath: "/usr/lib/libSystem.B.dylib")
            .write(to: fwDir.appendingPathComponent("SponsorSkip.dylib"))
        // System Swift dylib should be ignored
        try Self.makeMachODylibWithLoadCommand(installName: "@rpath/libswiftCore.dylib", linkedPath: "/usr/lib/libSystem.B.dylib")
            .write(to: fwDir.appendingPathComponent("libswiftCore.dylib"))

        let ipaURL = tempDir.appendingPathComponent("Modded.ipa")
        try ZipArchiveService.createArchive(from: stage, to: ipaURL, fileManager: fm)

        let vaultDir = tempDir.appendingPathComponent("Vault", isDirectory: true)
        let extracted = try IPATweakExtractor().extractTweaks(fromIPA: ipaURL, intoVaultDirectory: vaultDir)
        XCTAssertEqual(extracted.map(\.name), ["SponsorSkip.dylib"])
        XCTAssertTrue(fm.fileExists(atPath: extracted[0].stagedURL.path))
    }

    // MARK: - Binary Fixture Builders

    private static func makeMachOWithExistingLoadAndLimitedHeaderPadding(_ installPath: String) -> Data {
        let segmentCommandSize = 152
        let loadCommand = buildDylibLC(cmd: 0x0C, path: installPath)
        let sizeofCommands = segmentCommandSize + loadCommand.count
        let firstSectionOffset = 32 + sizeofCommands + 32
        var bytes = [UInt8](repeating: 0, count: 4096)
        writeU32(&bytes, 0, 0xFEEDFACF)
        writeU32(&bytes, 4, 0x0100000C)
        writeU32(&bytes, 8, 0)
        writeU32(&bytes, 12, 2)
        writeU32(&bytes, 16, 2)
        writeU32(&bytes, 20, UInt32(sizeofCommands))

        writeU32(&bytes, 32, 0x19) // LC_SEGMENT_64
        writeU32(&bytes, 36, UInt32(segmentCommandSize))
        writeU32(&bytes, 64, 4096) // vmsize
        writeU32(&bytes, 80, 4096) // filesize
        writeU32(&bytes, 96, 1) // nsects
        writeU32(&bytes, 144, 16) // section size
        writeU32(&bytes, 152, UInt32(firstSectionOffset)) // section file offset
        let loadCommandStart = 32 + segmentCommandSize
        bytes.replaceSubrange(loadCommandStart..<(32 + sizeofCommands), with: loadCommand)
        return Data(bytes)
    }

    private static func makeMachODylibWithLoadCommand(installName: String?, linkedPath: String) -> Data {
        var bytes = [UInt8](repeating: 0, count: 4096)
        writeU32(&bytes, 0, 0xFEEDFACF)
        writeU32(&bytes, 4, 0x0100000C) // CPU_TYPE_ARM64
        writeU32(&bytes, 8, 0)
        writeU32(&bytes, 12, installName == nil ? 2 : 6) // MH_EXECUTE or MH_DYLIB

        var commands: [UInt8] = []
        var ncmds: UInt32 = 0
        if let installName {
            commands.append(contentsOf: buildDylibLC(cmd: 0x0D, path: installName))
            ncmds += 1
        }
        commands.append(contentsOf: buildDylibLC(cmd: 0x0C, path: linkedPath))
        ncmds += 1

        writeU32(&bytes, 16, ncmds)
        writeU32(&bytes, 20, UInt32(commands.count))
        bytes.replaceSubrange(32..<(32 + commands.count), with: commands)
        return Data(bytes)
    }

    private static func buildDylibLC(cmd: UInt32, path: String) -> [UInt8] {
        let utf8 = Array(path.utf8) + [0]
        let size = (24 + utf8.count + 7) & ~7
        var buf = [UInt8](repeating: 0, count: size)
        writeU32(&buf, 0, cmd)
        writeU32(&buf, 4, UInt32(size))
        writeU32(&buf, 8, 24)
        writeU32(&buf, 12, 2)
        writeU32(&buf, 16, 0x00010000)
        writeU32(&buf, 20, 0x00010000)
        buf.replaceSubrange(24..<(24 + utf8.count), with: utf8)
        return buf
    }

    private static func makeSingleFileTar(filePath: String, content: Data) -> Data {
        var header = [UInt8](repeating: 0, count: 512)
        let nameBytes = Array(filePath.utf8.prefix(99))
        header.replaceSubrange(0..<nameBytes.count, with: nameBytes)

        let modeStr = Array("0000644\0".utf8)
        header.replaceSubrange(100..<(100 + modeStr.count), with: modeStr)

        let octalSize = String(content.count, radix: 8)
        let paddedSize = String(repeating: "0", count: max(0, 11 - octalSize.count)) + octalSize + "\0"
        let sizeBytes = Array(paddedSize.utf8)
        header.replaceSubrange(124..<(124 + sizeBytes.count), with: sizeBytes)

        header[156] = 0x30 // regular file '0'
        let magic = Array("ustar\0".utf8)
        header.replaceSubrange(257..<(257 + magic.count), with: magic)

        // Checksum field filled with spaces for sum calculation
        for idx in 148..<156 { header[idx] = 0x20 }
        let sum = header.reduce(0) { $0 + Int($1) }
        let sumOctal = String(sum, radix: 8)
        let sumField = Array((String(repeating: "0", count: max(0, 6 - sumOctal.count)) + sumOctal + "\0 ").utf8)
        header.replaceSubrange(148..<156, with: sumField.prefix(8))

        var out = Data(header)
        out.append(content)
        let rem = content.count % 512
        if rem != 0 {
            out.append(Data(repeating: 0, count: 512 - rem))
        }
        out.append(Data(repeating: 0, count: 1024))
        return out
    }

    private static func wrapInRawZstdFrame(_ payload: Data) -> Data {
        var out = Data()
        var magic = UInt32(0xFD2FB528).littleEndian
        withUnsafeBytes(of: &magic) { out.append(contentsOf: $0) }
        out.append(0xA0) // single_segment=1, fcs_flag=2 (4-byte FCS)
        var fcs = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &fcs) { out.append(contentsOf: $0) }
        let blockHeader = UInt32(1 | (0 << 1) | (payload.count << 3))
        out.append(UInt8(blockHeader & 0xFF))
        out.append(UInt8((blockHeader >> 8) & 0xFF))
        out.append(UInt8((blockHeader >> 16) & 0xFF))
        out.append(payload)
        return out
    }

    private static func makeArArchive(_ members: [(String, Data)]) -> Data {
        var out = Data("!<arch>\n".utf8)
        for (name, payload) in members {
            let paddedName = name.padding(toLength: 16, withPad: " ", startingAt: 0)
            let paddedTime = "0".padding(toLength: 12, withPad: " ", startingAt: 0)
            let paddedUID = "0".padding(toLength: 6, withPad: " ", startingAt: 0)
            let paddedGID = "0".padding(toLength: 6, withPad: " ", startingAt: 0)
            let paddedMode = "100644".padding(toLength: 8, withPad: " ", startingAt: 0)
            let paddedSize = "\(payload.count)".padding(toLength: 10, withPad: " ", startingAt: 0)
            let header = "\(paddedName)\(paddedTime)\(paddedUID)\(paddedGID)\(paddedMode)\(paddedSize)`\n"
            out.append(Data(header.utf8))
            out.append(payload)
            if payload.count % 2 != 0 {
                out.append(0x0A)
            }
        }
        return out
    }

    private static func writeU32(_ buf: inout [UInt8], _ offset: Int, _ val: UInt32) {
        buf[offset] = UInt8(val & 0xFF)
        buf[offset + 1] = UInt8((val >> 8) & 0xFF)
        buf[offset + 2] = UInt8((val >> 16) & 0xFF)
        buf[offset + 3] = UInt8((val >> 24) & 0xFF)
    }
}
