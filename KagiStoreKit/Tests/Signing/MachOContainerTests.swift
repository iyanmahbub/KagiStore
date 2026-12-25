//
//  MachOContainerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Fat/thin handling, the FairPlay guard, __LINKEDIT growth, and the
/// guest-dylib preparation.
final class MachOContainerTests: XCTestCase {
    private static let imageEnd = 8_704  // header + commands, padded,
    // then a 512-byte __LINKEDIT
    private static let linkeditStart = 8_192

    /// Builds a thin 64-bit executable: optional __PAGEZERO, __TEXT with
    /// one section, an optional dylib load command, an optional
    /// encryption command, and __LINKEDIT ending at `imageEnd`.
    private func makeImage(
        pagezero: Bool = false,
        encrypted: Bool = false,
        loadDylib: String? = nil
    ) -> Data {
        var commands = Data()
        var count: UInt32 = 0

        func segment(
            name: String, vmaddr: UInt64, vmsize: UInt64,
            fileoff: UInt64, filesize: UInt64,
            sections: [(String, UInt64)] = []
        ) {
            var command = Data()
            command.appendUInt32(0x19)
            command.appendUInt32(UInt32(72 + sections.count * 80))
            var nameField = Data(name.utf8)
            nameField.append(Data(repeating: 0, count: 16 - nameField.count))
            command.append(nameField)
            command.appendUInt64(vmaddr)
            command.appendUInt64(vmsize)
            command.appendUInt64(fileoff)
            command.appendUInt64(filesize)
            command.appendUInt32(7)  // maxprot
            command.appendUInt32(5)  // initprot
            command.appendUInt32(UInt32(sections.count))
            command.appendUInt32(0)  // flags
            for (sectionName, sectionSize) in sections {
                var sect = Data(sectionName.utf8)
                sect.append(Data(repeating: 0, count: 16 - sect.count))
                var seg = Data("__TEXT".utf8)
                seg.append(Data(repeating: 0, count: 16 - seg.count))
                sect.append(seg)
                sect.appendUInt64(0x1_0000_0000)  // addr
                sect.appendUInt64(sectionSize)  // size (the room check)
                sect.appendUInt32(0x4000)  // offset
                sect.appendUInt32(2)  // align
                sect.appendUInt32(0)  // reloff
                sect.appendUInt32(0)  // nreloc
                sect.appendUInt32(0)  // flags
                sect.appendUInt32(0)  // reserved1
                sect.appendUInt32(0)  // reserved2
                sect.appendUInt32(0)  // reserved3
                command.append(sect)
            }
            commands.append(command)
            count += 1
        }

        if pagezero {
            segment(
                name: "__PAGEZERO", vmaddr: 0, vmsize: 0x1_0000,
                fileoff: 0, filesize: 0)
        }
        segment(
            name: "__TEXT", vmaddr: 0x1_0000_0000, vmsize: 0x2_0000,
            fileoff: 0, filesize: UInt64(Self.imageEnd),
            sections: [("__text", 4_096)])
        if let loadDylib {
            let raw = Array(loadDylib.utf8) + [0]
            let padded = (raw.count + 7) & ~7
            var command = Data()
            command.appendUInt32(0x0C)
            command.appendUInt32(UInt32(24 + padded))
            command.appendUInt32(0)  // timestamp
            command.appendUInt32(1)  // current version
            command.appendUInt32(1)  // compatibility version
            command.appendUInt32(24)  // name offset
            command.append(Data(raw))
            command.append(Data(repeating: 0, count: padded - raw.count))
            commands.append(command)
            count += 1
        }
        if encrypted {
            var command = Data()
            command.appendUInt32(0x21)
            command.appendUInt32(20)
            command.appendUInt32(0)  // cryptoff
            command.appendUInt32(0)  // cryptsize
            command.appendUInt32(1)  // cryptid — FairPlay active
            commands.append(command)
            count += 1
        }
        segment(
            name: "__LINKEDIT", vmaddr: 0x1_0002_0000, vmsize: 0x2_0000,
            fileoff: UInt64(Self.linkeditStart), filesize: 512)

        var header = Data()
        header.appendUInt32(0xFEED_FACF)
        header.appendUInt32(0x0100_000C)
        header.appendUInt32(0)
        header.appendUInt32(2)  // MH_EXECUTE
        header.appendUInt32(count)
        header.appendUInt32(UInt32(commands.count))
        header.appendUInt32(0x0020_0085)
        header.appendUInt32(0)

        var image = header + commands
        image.append(Data(repeating: 0, count: Self.imageEnd - image.count))
        return image
    }

    func testFreshSlotIsLaidOutAfterLinkedit() throws {
        var image = try MachOImage(data: makeImage())
        XCTAssertFalse(image.hasSignatureSlot)
        XCTAssertEqual(try image.signatureContentEnd(), Self.imageEnd)

        let range = try image.prepareSignatureSlot(
            contentEnd: Self.imageEnd, blobSize: 100)
        XCTAssertEqual(range, 0..<Self.imageEnd)
        // __LINKEDIT grew to cover the signature.
        XCTAssertEqual(
            image.linkeditRange?.upperBound,
            Self.imageEnd + 100)

        let reparsed = try MachOImage(data: image.data)
        XCTAssertEqual(try reparsed.signatureContentEnd(), Self.imageEnd)
        XCTAssertEqual(
            reparsed.linkeditRange?.upperBound,
            Self.imageEnd + 100)
    }

    func testEncryptionIsDetected() throws {
        let encrypted = try MachOImage(data: makeImage(encrypted: true))
        XCTAssertTrue(encrypted.isEncrypted)
        let plain = try MachOImage(data: makeImage())
        XCTAssertFalse(plain.isEncrypted)
    }

    func testMakeDylibConvertsExecutable() throws {
        var image = try MachOImage(
            data: makeImage(
                pagezero: true,
                loadDylib: "@executable_path/Frameworks/Guest.dylib"))
        XCTAssertTrue(try image.makeDylib())
        let data = image.data
        // filetype → MH_DYLIB
        XCTAssertEqual(Int(data[12]), 6)
        // __PAGEZERO now occupies one page at the fixed address.
        var cursor = 32
        var sawPagezero = false
        var sawRewritten = false
        let sizeofcmds =
            Int(data[20]) | (Int(data[21]) << 8)
            | (Int(data[22]) << 16) | (Int(data[23]) << 24)
        while cursor + 8 <= 32 + sizeofcmds {
            let cmd =
                UInt32(data[cursor]) | (UInt32(data[cursor + 1]) << 8)
                | (UInt32(data[cursor + 2]) << 16) | (UInt32(data[cursor + 3]) << 24)
            let size =
                Int(data[cursor + 4]) | (Int(data[cursor + 5]) << 8)
                | (Int(data[cursor + 6]) << 16) | (Int(data[cursor + 7]) << 24)
            if cmd == 0x19,
                String(
                    decoding: data[(cursor + 8)..<(cursor + 24)]
                        .prefix(while: { $0 != 0 }), as: UTF8.self) == "__PAGEZERO"
            {
                sawPagezero = true
                let vmaddr =
                    UInt64(data[cursor + 24])
                    | (UInt64(data[cursor + 25]) << 8)
                    | (UInt64(data[cursor + 26]) << 16)
                    | (UInt64(data[cursor + 27]) << 24)
                XCTAssertEqual(vmaddr, 0xFFFFC000)
            }
            if cmd == 0x0C {
                let name = String(
                    decoding: data[(cursor + 24)..<(cursor + size)]
                        .prefix(while: { $0 != 0 }), as: UTF8.self)
                if name.hasPrefix("@loader_path/") { sawRewritten = true }
            }
            cursor += size
        }
        XCTAssertTrue(sawPagezero)
        XCTAssertTrue(sawRewritten)
    }

    func testFatSlicesRoundTrip() throws {
        let slice = makeImage()
        let fat = try MachOFatImage.reassemble([
            .init(cputype: 0x0100_000C, cpusubtype: 0, align: 12, data: slice),
            .init(cputype: 0x0100_0007, cpusubtype: 3, align: 12, data: slice),
        ])
        XCTAssertTrue(MachOFatImage.looksLikeFat(fat))
        let parsed = try MachOFatImage.parse(fat)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].cputype, 0x0100_000C)
        XCTAssertEqual(parsed[1].cputype, 0x0100_0007)
        for entry in parsed {
            XCTAssertEqual(entry.offset % 4_096, 0, "slice stays aligned")
            XCTAssertEqual(entry.data, slice)
        }

        // Whole-container dylib preparation converts both slices.
        let patched = try MachOFatImage.makeDylib(fat)
        for entry in try MachOFatImage.parse(patched) {
            XCTAssertEqual(Int(entry.data[12]), 6)
        }
    }

    func testMachOCollectionResolvesFrameworkBinarySymlinksWithoutDuplicatingTargets() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("macho-symlink-\(UUID().uuidString)", isDirectory: true)
        let framework = workspace.appendingPathComponent(
            "Payload/Demo.app/Frameworks/Kit.framework", isDirectory: true)
        let target = framework.appendingPathComponent("Versions/A/Kit")
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try makeImage().write(to: target)
        try FileManager.default.createSymbolicLink(
            atPath: framework.appendingPathComponent("Kit").path,
            withDestinationPath: "Versions/A/Kit")

        let images = try BundleSigningSupport.collectMachOImages(in: workspace)
        XCTAssertEqual(images.map(\.standardizedFileURL.path), [target.standardizedFileURL.path])
    }

    func testRecognizedUnsupportedThinFormatsAreNotSilentlyIgnored() {
        let thin32 = Data([0xCE, 0xFA, 0xED, 0xFE]) + Data(repeating: 0, count: 28)
        let thinBE = Data([0xFE, 0xED, 0xFA, 0xCF]) + Data(repeating: 0, count: 28)
        XCTAssertTrue(MachOImage.looksLikeMachO(thin32))
        XCTAssertTrue(MachOImage.looksLikeMachO(thinBE))
        XCTAssertThrowsError(try MachOImage(data: thin32)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .notMachO)
        }
        XCTAssertThrowsError(try MachOImage(data: thinBE)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .notMachO)
        }
        let fat64 = Data([0xCA, 0xFE, 0xBA, 0xBF]) + Data(repeating: 0, count: 28)
        XCTAssertTrue(MachOImage.looksLikeMachO(fat64))
        XCTAssertThrowsError(try MachOImage(data: fat64)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .universalUnsupported)
        }
    }

    func testMalformedSegmentGeometryIsRejectedBeforeSigning() throws {
        var data = makeImage()
        let linkedit = 32 + 152
        for index in 0..<4 { data[linkedit + 44 + index] = 0xFF }
        XCTAssertThrowsError(try MachOImage(data: data)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .truncated)
        }
    }

    func testMalformedEncryptionCommandSizesAreRejectedBeforeSigning() {
        let encryption = 32 + 152
        var wrongLegacySize = makeImage(encrypted: true)
        wrongLegacySize[encryption + 4] = 24
        XCTAssertThrowsError(try MachOImage(data: wrongLegacySize)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .truncated)
        }
        var wrong64Size = makeImage(encrypted: true)
        wrong64Size[encryption] = 0x2C
        XCTAssertThrowsError(try MachOImage(data: wrong64Size)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .truncated)
        }
        var duplicate = makeImage(encrypted: true)
        let end = 32 + 152 + 20 + 72
        for index in 0..<20 { duplicate[end + index] = duplicate[encryption + index] }
        duplicate[end + 16] = 0
        duplicate[16] = 4
        duplicate[20] = 8  // sizeofcmds = 264
        duplicate[21] = 1
        XCTAssertThrowsError(try MachOImage(data: duplicate)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .truncated)
        }
    }

    func testMachOCollectionRejectsUnsupportedUniversalByteOrderBeforeSigning() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("macho-fat64-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try Data([0xCA, 0xFE, 0xBA, 0xBF]).write(
            to: workspace.appendingPathComponent("UnsupportedBinary"))

        XCTAssertThrowsError(try BundleSigningSupport.collectMachOImages(in: workspace)) {
            XCTAssertTrue($0.localizedDescription.contains("Unsupported universal Mach-O"))
        }
    }

    func testStructuralVerifierRejectsUnsignedUniversalSlices() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("unsigned-fat-signature-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fat = try MachOFatImage.reassemble([
            .init(cputype: 0x0100_000C, cpusubtype: 0, align: 12, data: makeImage()),
        ])
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/Demo.app/Info.plist", data: Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
              <key>CFBundleIdentifier</key><string>com.example.demo</string>
              <key>CFBundleExecutable</key><string>Demo</string>
            </dict></plist>
            """.utf8))
        try writer.addFile(
            path: "Payload/Demo.app/embedded.mobileprovision", data: Data("fixture".utf8))
        try writer.addFile(path: "Payload/Demo.app/Demo", data: fat)
        let output = directory.appendingPathComponent("unsigned.ipa")
        try writer.write(to: output)

        XCTAssertThrowsError(try StructuralVerifier.verify(
            outputURL: output,
            expectedIdentifier: "com.example.demo",
            expectedImageCount: 1)) { error in
            XCTAssertTrue(error.localizedDescription.contains("universal slice"))
        }
    }

    func testDeepVerifierRejectsUnsignedUniversalSlices() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("unsigned-fat-deep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fat = try MachOFatImage.reassemble([
            .init(cputype: 0x0100_000C, cpusubtype: 0, align: 12, data: makeImage()),
        ])
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/Demo.app/Info.plist", data: Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
              <key>CFBundleIdentifier</key><string>com.example.demo</string>
              <key>CFBundleExecutable</key><string>Demo</string>
            </dict></plist>
            """.utf8))
        try writer.addFile(path: "Payload/Demo.app/Demo", data: fat)
        let output = directory.appendingPathComponent("unsigned.ipa")
        try writer.write(to: output)

        XCTAssertThrowsError(try SignatureVerifier.verify(
            outputURL: output, expectedCertificateDER: Data([1]))) { error in
            XCTAssertEqual(error as? SignatureVerifier.VerificationError,
                .missingSignature(path: "Payload/Demo.app/Demo"))
        }
    }

    func testInspectionParsesFat32AndFat64ByteOrders() throws {
        func encoded(_ value: UInt64, width: Int, littleEndian: Bool) -> Data {
            var result = Data()
            for byte in 0..<width {
                let shift = littleEndian ? byte * 8 : (width - byte - 1) * 8
                result.append(UInt8(truncatingIfNeeded: value >> shift))
            }
            return result
        }
        func container(is64: Bool, littleEndian: Bool) -> Data {
            let tableEnd = 8 + (is64 ? 32 : 20)
            let magic: [UInt8]
            switch (is64, littleEndian) {
            case (false, false): magic = [0xCA, 0xFE, 0xBA, 0xBE]
            case (false, true): magic = [0xBE, 0xBA, 0xFE, 0xCA]
            case (true, false): magic = [0xCA, 0xFE, 0xBA, 0xBF]
            case (true, true): magic = [0xBF, 0xBA, 0xFE, 0xCA]
            }
            var data = Data(magic)
            data.append(encoded(1, width: 4, littleEndian: littleEndian))
            data.append(encoded(0x0100_000C, width: 4, littleEndian: littleEndian))
            data.append(encoded(0, width: 4, littleEndian: littleEndian))
            data.append(encoded(UInt64(tableEnd), width: is64 ? 8 : 4, littleEndian: littleEndian))
            data.append(encoded(4, width: is64 ? 8 : 4, littleEndian: littleEndian))
            data.append(encoded(0, width: 4, littleEndian: littleEndian))
            if is64 { data.append(encoded(0, width: 4, littleEndian: littleEndian)) }
            data.append(Data([0xCF, 0xFA, 0xED, 0xFE]))
            return data
        }
        let cases: [(Bool, Bool, MachOFatImage.InspectionFormat)] = [
            (false, false, .fat32BigEndian),
            (false, true, .fat32LittleEndian),
            (true, false, .fat64BigEndian),
            (true, true, .fat64LittleEndian),
        ]
        for (is64, littleEndian, expectedFormat) in cases {
            let bytes = container(is64: is64, littleEndian: littleEndian)
            XCTAssertTrue(MachOFatImage.isFatContainer(bytes))
            let parsed = try MachOFatImage.inspectionContainer(bytes)
            XCTAssertEqual(parsed.format, expectedFormat)
            XCTAssertEqual(parsed.slices.count, 1)
            XCTAssertEqual(parsed.slices[0].index, 0)
            XCTAssertEqual(parsed.slices[0].cputype, 0x0100_000C)
            XCTAssertEqual(parsed.slices[0].range, (is64 ? 40 : 28)..<(is64 ? 44 : 32))
            if expectedFormat != .fat32BigEndian {
                XCTAssertThrowsError(try MachOFatImage.parse(bytes),
                    "signing must explicitly reject formats it cannot preserve")
            }
        }
    }

    func testInspectionRejectsOverlappingFatSlices() throws {
        func appendBE(_ value: UInt32, to data: inout Data) {
            data.append(UInt8(truncatingIfNeeded: value >> 24))
            data.append(UInt8(truncatingIfNeeded: value >> 16))
            data.append(UInt8(truncatingIfNeeded: value >> 8))
            data.append(UInt8(truncatingIfNeeded: value))
        }
        var data = Data([0xCA, 0xFE, 0xBA, 0xBE])
        appendBE(2, to: &data)
        for cpu in [UInt32(0x0100_000C), UInt32(0x0100_0007)] {
            appendBE(cpu, to: &data)
            appendBE(0, to: &data)
            appendBE(48, to: &data) // same payload range is not permitted
            appendBE(4, to: &data)
            appendBE(0, to: &data)
        }
        data.append(Data([0xCF, 0xFA, 0xED, 0xFE]))
        XCTAssertThrowsError(try MachOFatImage.inspectionContainer(data)) { error in
            XCTAssertEqual(error as? MachOFatImage.FatError, .badLayout)
        }
        XCTAssertThrowsError(try MachOFatImage.parse(data)) { error in
            XCTAssertEqual(error as? MachOFatImage.FatError, .badLayout)
        }
    }

    func testProgressClampsToUnitInterval() {
        let over = SigningProgress(stage: .signing, fraction: 4)
        XCTAssertEqual(over.fraction, 1)
        let under = SigningProgress(stage: .unpacking, fraction: -2)
        XCTAssertEqual(under.fraction, 0)
        XCTAssertEqual(SigningProgressStage.repacking.rawValue, "repacking")
    }
}

private extension Data {
    mutating func appendUInt64(_ value: UInt64) {
        for index in 0..<8 {
            append(UInt8(truncatingIfNeeded: value >> (index * 8)))
        }
    }
}
