//
//  MachOParserSafetyTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Thin Mach-O parser safety: malformed, truncated, and hostile inputs
/// fail closed with a typed error and never trap the process.
///
/// Re-expresses the parser-safety and Mach-O-malformed scenarios as
/// KagiStore's own `MachOImage` contract: the header walk, the
/// load-command bounds checks, the universal-binary refusal, and the
/// signature-slot bookkeeping the signer depends on.
final class MachOParserSafetyTests: XCTestCase {
    // MARK: - Synthetic image builders

    private func le32(_ value: UInt32) -> Data {
        var le = value.littleEndian
        return withUnsafeBytes(of: &le) { Data($0) }
    }

    private func be32(_ value: UInt32) -> Data {
        var be = value.bigEndian
        return withUnsafeBytes(of: &be) { Data($0) }
    }

    /// A minimal 64-bit image: header plus one `LC_SEGMENT_64` for
    /// `__TEXT`, sized exactly so every prefix below the full length is
    /// a truncation.
    private func makeThinImage(flags: UInt32 = 0) -> Data {
        var d = Data()
        d.append(le32(0xFEED_FACF))  // MH_MAGIC_64
        d.append(le32(0x0100_000C))  // CPU_TYPE_ARM64
        d.append(le32(0))  // cpusubtype
        d.append(le32(2))  // MH_EXECUTE
        d.append(le32(1))  // ncmds
        d.append(le32(72))  // sizeofcmds
        d.append(le32(flags))  // flags
        d.append(le32(0))  // reserved
        d.append(le32(0x19))  // LC_SEGMENT_64
        d.append(le32(72))  // cmdsize
        d.append(Data("__TEXT".utf8) + Data(repeating: 0, count: 10))
        d.append(le32(0)); d.append(le32(0))  // vmaddr low/high
        d.append(le32(104)); d.append(le32(0))  // vmsize low/high
        d.append(le32(0)); d.append(le32(0))  // fileoff low/high
        d.append(le32(104)); d.append(le32(0))  // filesize low/high
        d.append(le32(7))  // maxprot
        d.append(le32(5))  // initprot
        d.append(le32(0))  // nsects
        d.append(le32(0))  // flags
        return d
    }

    /// Appends an `LC_CODE_SIGNATURE` command pointing at `dataoff`.
    private func appendingCodeSignature(
        to image: Data, dataoff: UInt32,
        datasize: UInt32 = 16
    ) -> Data {
        var d = image
        // ncmds: 1 -> 2, sizeofcmds: 72 -> 88.
        d.replaceSubrange(16..<20, with: le32(2))
        d.replaceSubrange(20..<24, with: le32(88))
        d.append(le32(0x1D))  // LC_CODE_SIGNATURE
        d.append(le32(16))  // cmdsize
        d.append(le32(dataoff))
        d.append(le32(datasize))
        return d
    }

    // MARK: - Header walk

    func testMinimalImageParsesCleanly() throws {
        let image = try MachOImage(data: makeThinImage())
        XCTAssertFalse(image.hasSignatureSlot)
        XCTAssertNil(image.signatureDataOffset)
        XCTAssertFalse(image.isEncrypted)
        XCTAssertEqual(image.headerFlags, 0)
        XCTAssertFalse(image.isPIE)
        XCTAssertFalse(image.allowsStackExecution)
        XCTAssertEqual(image.loadCommandsEnd, 104)
        XCTAssertEqual(image.textSegmentRange, 0..<104)
    }

    func testHeaderHardeningFlagsAreExposed() throws {
        // MH_PIE (0x0020_0000) plus MH_ALLOW_STACK_EXECUTION (0x0002_0000).
        let image = try MachOImage(data: makeThinImage(flags: 0x0022_0000))
        XCTAssertEqual(image.headerFlags, 0x0022_0000)
        XCTAssertTrue(image.isPIE)
        XCTAssertTrue(image.allowsStackExecution)
    }

    func testTinyInputsAreTruncated() {
        for bytes in [Data(), Data([0xCF, 0xFA]), Data(repeating: 0, count: 31)] {
            XCTAssertThrowsError(try MachOImage(data: bytes)) { error in
                XCTAssertEqual(error as? MachOImage.MachOError, .truncated)
            }
        }
    }

    func testForeignDataIsNotMachO() {
        for bytes in [Data([0x50, 0x4B, 0x03, 0x04]), Data(repeating: 0, count: 64)] {
            XCTAssertThrowsError(try MachOImage(data: bytes)) { error in
                XCTAssertEqual(error as? MachOImage.MachOError, .notMachO)
            }
        }
    }

    func testUniversalHeadersAreRefusedNotParsedAsThin() {
        var fat = be32(0xCAFE_BABE)
        fat.append(Data(repeating: 0, count: 64))
        XCTAssertThrowsError(try MachOImage(data: fat)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .universalUnsupported)
        }
        var swapped = be32(0xBFBA_FECA)
        swapped.append(Data(repeating: 0, count: 64))
        XCTAssertThrowsError(try MachOImage(data: swapped)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .universalUnsupported)
        }
    }

    func testTruncationSweepFailsClosedAtEveryPrefix() {
        let image = makeThinImage()
        for size in 0..<image.count {
            let prefix = image.prefix(size)
            XCTAssertThrowsError(
                try MachOImage(data: Data(prefix)), "prefix \(size) must not parse"
            ) { error in
                XCTAssertEqual(
                    error as? MachOImage.MachOError, .truncated,
                    "prefix \(size)")
            }
        }
    }

    func testInflatedCommandCountIsRefused() {
        var image = makeThinImage()
        image.replaceSubrange(16..<20, with: le32(0xFFFF))  // ncmds
        XCTAssertThrowsError(try MachOImage(data: image)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .truncated)
        }
    }

    func testUndersizedAndOversizedCommandsAreRefused() {
        var undersized = makeThinImage()
        undersized.replaceSubrange(36..<40, with: le32(4))  // cmdsize < 8
        XCTAssertThrowsError(try MachOImage(data: undersized)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .truncated)
        }

        var oversized = makeThinImage()
        oversized.replaceSubrange(36..<40, with: le32(4_096))  // past the table
        XCTAssertThrowsError(try MachOImage(data: oversized)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .truncated)
        }
    }

    func testDeterministicCorruptionNeverTraps() {
        let original = [UInt8](makeThinImage())
        var generator = SplitMix64(seed: 0x5EED_CAFE)
        for round in 0..<200 {
            var bytes = original
            let index = Int.random(in: 0..<bytes.count, using: &generator)
            bytes[index] = UInt8.random(in: 0...255, using: &generator)
            do {
                _ = try MachOImage(data: Data(bytes))
            } catch let error as MachOImage.MachOError {
                _ = error  // typed refusal is the contract under corruption
            } catch {
                XCTFail("round \(round): untyped error \(error)")
            }
        }
    }

    // MARK: - Recognition

    func testLooksLikeMachORecognition() {
        XCTAssertTrue(MachOImage.looksLikeMachO(Data([0xCF, 0xFA, 0xED, 0xFE])))
        XCTAssertTrue(MachOImage.looksLikeMachO(Data([0xCE, 0xFA, 0xED, 0xFE])))
        XCTAssertTrue(MachOImage.looksLikeMachO(Data([0xCA, 0xFE, 0xBA, 0xBE])))
        XCTAssertTrue(MachOImage.looksLikeMachO(Data([0xBE, 0xBA, 0xFE, 0xCA])))
        XCTAssertFalse(MachOImage.looksLikeMachO(Data([0x50, 0x4B, 0x03, 0x04])))
        XCTAssertFalse(MachOImage.looksLikeMachO(Data([0xCF, 0xFA])))
        XCTAssertFalse(MachOImage.looksLikeMachO(Data()))
    }

    // MARK: - Signature bookkeeping

    func testEncryptedBinaryRaisesTheFlag() throws {
        var d = makeThinImage()
        d.replaceSubrange(16..<20, with: le32(2))  // ncmds
        d.replaceSubrange(20..<24, with: le32(92))  // sizeofcmds
        d.append(le32(0x21))  // LC_ENCRYPTION_INFO
        d.append(le32(20))  // cmdsize
        d.append(le32(0))  // cryptoff
        d.append(le32(0))  // cryptsize
        d.append(le32(1))  // cryptid: live
        let image = try MachOImage(data: d)
        XCTAssertTrue(image.isEncrypted)
    }

    func testSignatureSlotPastEndOfFileIsTruncated() throws {
        let image = try MachOImage(
            data: appendingCodeSignature(to: makeThinImage(), dataoff: 9_999))
        XCTAssertEqual(image.signatureDataOffset, 9_999)
        XCTAssertThrowsError(try image.signatureContentEnd()) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .truncated)
        }
    }

    func testFirstTimeSignatureLayoutNeedsRoomForASection() {
        // No section table and no slot: the layout guard must refuse
        // rather than point into the command bytes.
        XCTAssertThrowsError(
            try MachOImage(data: makeThinImage())
                .signatureContentEnd()
        ) { error in
            XCTAssertEqual(
                error as? MachOImage.MachOError,
                .noRoomForSignature)
        }
    }
}

/// Deterministic generator for the corruption sweep.
private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
