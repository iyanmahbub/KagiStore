// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import XCTest

final class NativeCodeSignerTests: XCTestCase {
    private let signer = NativeCodeSigner()

    func testSHA256MatchesKnownVector() throws {
        let digest = try signer.sha256(Data("abc".utf8))
        XCTAssertEqual(digest.map { String(format: "%02x", $0) }.joined(),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testMachOInspectionRejectsNonMachOInput() {
        XCTAssertThrowsError(try signer.inspectMachO(Data("not Mach-O".utf8))) { error in
            XCTAssertEqual(error as? NativeCodeSigner.SignerError, .malformedData)
        }
    }

    func testMachOInspectionReadsCodeSignatureCommand() throws {
        var macho = Self.empty64BitMachO()
        macho.replaceSubrange(16..<20, with: Self.littleEndian(1))
        macho.replaceSubrange(20..<24, with: Self.littleEndian(16))
        macho.append(contentsOf: Self.littleEndian(0x1d))
        macho.append(contentsOf: Self.littleEndian(16))
        macho.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])

        let result = try signer.inspectMachO(Data(macho))

        XCTAssertTrue(result.is64Bit)
        XCTAssertFalse(result.isUniversal)
        XCTAssertTrue(result.hasCodeSignature)
        XCTAssertEqual(result.loadCommandCount, 1)
        XCTAssertEqual(result.architectureCount, 1)
    }

    func testFatMachOInspectionReadsBigEndianArchitectureTable() throws {
        var archive = [UInt8](arrayLiteral: 0xca, 0xfe, 0xba, 0xbe)
        archive.append(contentsOf: Self.bigEndian(1))
        archive.append(contentsOf: [0, 0, 0, 0])
        archive.append(contentsOf: [0, 0, 0, 0])
        archive.append(contentsOf: Self.bigEndian(28))
        archive.append(contentsOf: Self.bigEndian(32))
        archive.append(contentsOf: Self.bigEndian(0))
        archive.append(contentsOf: Self.empty64BitMachO())

        let result = try signer.inspectMachO(Data(archive))

        XCTAssertTrue(result.isUniversal)
        XCTAssertEqual(result.architectureCount, 1)
        XCTAssertTrue(result.is64Bit)
    }

    func testFatMachOInspectionReadsLittleEndianArchitectureTable() throws {
        var archive = [UInt8](arrayLiteral: 0xbe, 0xba, 0xfe, 0xca)
        archive.append(contentsOf: Self.littleEndian(1))
        archive.append(contentsOf: [0, 0, 0, 0])
        archive.append(contentsOf: [0, 0, 0, 0])
        archive.append(contentsOf: Self.littleEndian(28))
        archive.append(contentsOf: Self.littleEndian(32))
        archive.append(contentsOf: Self.littleEndian(0))
        archive.append(contentsOf: Self.empty64BitMachO())

        let result = try signer.inspectMachO(Data(archive))

        XCTAssertTrue(result.isUniversal)
        XCTAssertEqual(result.architectureCount, 1)
        XCTAssertTrue(result.is64Bit)
    }

    func testFatMachOInspectionReadsBigEndianFat64ArchitectureTable() throws {
        var archive = [UInt8](arrayLiteral: 0xca, 0xfe, 0xba, 0xbf)
        archive.append(contentsOf: Self.bigEndian(1))
        archive.append(contentsOf: [0, 0, 0, 0])
        archive.append(contentsOf: [0, 0, 0, 0])
        archive.append(contentsOf: Self.bigEndian64(40))
        archive.append(contentsOf: Self.bigEndian64(32))
        archive.append(contentsOf: Self.bigEndian(0))
        archive.append(contentsOf: Self.bigEndian(0))
        archive.append(contentsOf: Self.empty64BitMachO())

        let result = try signer.inspectMachO(Data(archive))

        XCTAssertTrue(result.isUniversal)
        XCTAssertEqual(result.architectureCount, 1)
        XCTAssertTrue(result.is64Bit)
    }

    func testFatMachOInspectionReadsLittleEndianFat64ArchitectureTable() throws {
        var archive = [UInt8](arrayLiteral: 0xbf, 0xba, 0xfe, 0xca)
        archive.append(contentsOf: Self.littleEndian(1))
        archive.append(contentsOf: [0, 0, 0, 0])
        archive.append(contentsOf: [0, 0, 0, 0])
        archive.append(contentsOf: Self.littleEndian64(40))
        archive.append(contentsOf: Self.littleEndian64(32))
        archive.append(contentsOf: Self.littleEndian(0))
        archive.append(contentsOf: Self.littleEndian(0))
        archive.append(contentsOf: Self.empty64BitMachO())

        let result = try signer.inspectMachO(Data(archive))

        XCTAssertTrue(result.isUniversal)
        XCTAssertEqual(result.architectureCount, 1)
        XCTAssertTrue(result.is64Bit)
    }

    func testZIPInspectionReadsStandardEndRecordAndComment() throws {
        var archive = Self.emptyZIP()
        archive[20] = 3
        archive.append(contentsOf: [0x4b, 0x61, 0x67])

        let result = try signer.inspectArchive(Data(archive))

        XCTAssertFalse(result.isZIP64)
        XCTAssertEqual(result.entryCount, 0)
        XCTAssertEqual(result.centralDirectoryOffset, 0)
        XCTAssertEqual(result.centralDirectorySize, 0)
    }

    func testZIPInspectionRejectsTrailingData() {
        var archive = Self.emptyZIP()
        archive.append(0)

        XCTAssertThrowsError(try signer.inspectArchive(Data(archive))) { error in
            XCTAssertEqual(error as? NativeCodeSigner.SignerError, .malformedData)
        }
    }

    func testZIP64InspectionReadsTheExtendedEndRecord() throws {
        var archive = [UInt8](arrayLiteral: 0x50, 0x4b, 0x06, 0x06)
        archive.append(contentsOf: Self.littleEndian64(44))
        archive.append(contentsOf: Self.littleEndian16(45))
        archive.append(contentsOf: Self.littleEndian16(45))
        archive.append(contentsOf: Self.littleEndian(0))
        archive.append(contentsOf: Self.littleEndian(0))
        archive.append(contentsOf: Self.littleEndian64(0))
        archive.append(contentsOf: Self.littleEndian64(0))
        archive.append(contentsOf: Self.littleEndian64(0))
        archive.append(contentsOf: Self.littleEndian64(0))
        archive.append(contentsOf: [0x50, 0x4b, 0x06, 0x07])
        archive.append(contentsOf: Self.littleEndian(0))
        archive.append(contentsOf: Self.littleEndian64(0))
        archive.append(contentsOf: Self.littleEndian(1))
        archive.append(contentsOf: [0x50, 0x4b, 0x05, 0x06])
        archive.append(contentsOf: Self.littleEndian16(0))
        archive.append(contentsOf: Self.littleEndian16(0))
        archive.append(contentsOf: Self.littleEndian16(UInt16.max))
        archive.append(contentsOf: Self.littleEndian16(UInt16.max))
        archive.append(contentsOf: Self.littleEndian(UInt32.max))
        archive.append(contentsOf: Self.littleEndian(UInt32.max))
        archive.append(contentsOf: Self.littleEndian16(0))

        XCTAssertEqual(
            archive.count,
            98,
            "ZIP64 fixture should contain a 56-byte record, 20-byte locator, and 22-byte EOCD"
        )
        let result = try signer.inspectArchive(Data(archive))

        XCTAssertTrue(result.isZIP64)
        XCTAssertEqual(result.entryCount, 0)
        XCTAssertEqual(result.centralDirectoryOffset, 0)
        XCTAssertEqual(result.centralDirectorySize, 0)
    }

    func testSymbolRebinderRejectsAnEmptyBindingList() {
        XCTAssertThrowsError(try NativeSymbolRebinder.rebind([])) { error in
            XCTAssertEqual(error as? NativeSymbolRebinder.RebindingError, .noBindings)
        }
    }

    func testDetachedCMSRejectsMalformedPKCS12() {
        XCTAssertThrowsError(
            try signer.createDetachedCMSSignature(
                for: Data("payload".utf8),
                pkcs12: Data("not a PKCS#12 identity".utf8),
                passphrase: "incorrect"
            )
        ) { error in
            XCTAssertEqual(error as? NativeCodeSigner.SignerError, .invalidIdentity)
        }
    }

    private static func emptyZIP() -> [UInt8] {
        [
            0x50, 0x4b, 0x05, 0x06,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00
        ]
    }

    private static func empty64BitMachO() -> [UInt8] {
        [
            0xcf, 0xfa, 0xed, 0xfe,
            0x00, 0x00, 0x00, 0x01,
            0x00, 0x00, 0x00, 0x00,
            0x02, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00
        ]
    }

    private static func littleEndian16(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xff), UInt8((value >> 8) & 0xff)]
    }

    private static func littleEndian(_ value: UInt32) -> [UInt8] {
        [
            UInt8(value & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 24) & 0xff)
        ]
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff)
        ]
    }

    private static func littleEndian64(_ value: UInt64) -> [UInt8] {
        (0..<8).map { offset in
            UInt8((value >> (offset * 8)) & 0xff)
        }
    }

    private static func bigEndian64(_ value: UInt64) -> [UInt8] {
        (0..<8).map { offset in
            UInt8((value >> ((7 - offset) * 8)) & 0xff)
        }
    }
}
