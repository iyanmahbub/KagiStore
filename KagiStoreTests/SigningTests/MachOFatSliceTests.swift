//
//  MachOFatSliceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Fat (universal) container handling: the parser accepts only well-formed
/// `FAT_MAGIC` layouts, refuses everything else with a typed error, and
/// reassembly is a round trip over patched slices.
///
/// Re-expresses the fat Mach-O scenarios — unsupported magic refused,
/// slice-bounds enforcement, absurd geometry rejected — against
/// KagiStore's `MachOFatImage`.
final class MachOFatSliceTests: XCTestCase {
    // MARK: - Builders

    private func be32(_ value: UInt32) -> Data {
        var be = value.bigEndian
        return withUnsafeBytes(of: &be) { Data($0) }
    }

    private func le32(_ value: UInt32) -> Data {
        var le = value.littleEndian
        return withUnsafeBytes(of: &le) { Data($0) }
    }

    private func thinPayload(tag: UInt8, size: Int) -> Data {
        var d = Data([0xCF, 0xFA, 0xED, 0xFE])
        d.append(Data(repeating: tag, count: max(0, size - 4)))
        return d
    }

    /// Two arm64/armv7 slices with explicit offsets.
    private func fatContainer(
        slices: [(
            cputype: UInt32, cpusubtype: UInt32,
            offset: UInt32, data: Data
        )],
        align: UInt32 = 0
    ) -> Data {
        var d = Data([0xCA, 0xFE, 0xBA, 0xBE])
        d.append(be32(UInt32(slices.count)))
        for slice in slices {
            d.append(be32(slice.cputype))
            d.append(be32(slice.cpusubtype))
            d.append(be32(slice.offset))
            d.append(be32(UInt32(slice.data.count)))
            d.append(be32(align))
        }
        // Pad to the first slice offset when the table is shorter.
        let tableEnd = 8 + slices.count * 20
        let firstOffset = slices.map(\.offset).min().map { Int($0) } ?? tableEnd
        if firstOffset > tableEnd {
            d.append(Data(repeating: 0, count: firstOffset - tableEnd))
        }
        var cursor = d.count
        for slice in slices {
            if Int(slice.offset) > cursor {
                d.append(Data(repeating: 0, count: Int(slice.offset) - cursor))
                cursor = Int(slice.offset)
            }
            d.append(slice.data)
            cursor += slice.data.count
        }
        return d
    }

    // MARK: - looksLikeFat

    func testLooksLikeFatRecognition() {
        var valid = Data([0xCA, 0xFE, 0xBA, 0xBE])
        valid.append(be32(2))
        valid.append(Data(repeating: 0, count: 40))
        XCTAssertTrue(MachOFatImage.looksLikeFat(valid))

        var zeroSlices = Data([0xCA, 0xFE, 0xBA, 0xBE])
        zeroSlices.append(be32(0))
        XCTAssertFalse(MachOFatImage.looksLikeFat(zeroSlices))

        var tooMany = Data([0xCA, 0xFE, 0xBA, 0xBE])
        tooMany.append(be32(33))
        XCTAssertFalse(MachOFatImage.looksLikeFat(tooMany))

        XCTAssertFalse(MachOFatImage.looksLikeFat(Data([0xCA, 0xFE])))
        XCTAssertFalse(
            MachOFatImage.looksLikeFat(
                Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0])))
    }

    // MARK: - parse

    func testParseExtractsBothSlices() throws {
        let arm64 = thinPayload(tag: 0xAA, size: 64)
        let armv7 = thinPayload(tag: 0xBB, size: 48)
        let fat = fatContainer(slices: [
            (cputype: 0x0100_000C, cpusubtype: 0, offset: 48, data: arm64),
            (cputype: 0x0000_000C, cpusubtype: 9, offset: UInt32(112), data: armv7),
        ])
        let slices = try MachOFatImage.parse(fat)
        XCTAssertEqual(slices.count, 2)
        XCTAssertEqual(slices[0].cputype, 0x0100_000C)
        XCTAssertEqual(slices[0].data, arm64)
        XCTAssertEqual(slices[1].cputype, 0x0000_000C)
        XCTAssertEqual(slices[1].data, armv7)
    }

    func testUnsupportedMagicsAreRefused() {
        for magic in [
            Data([0xCA, 0xFE, 0xBA, 0xBF]),
            Data([0xBF, 0xBA, 0xFE, 0xCA]),
            Data([0xBE, 0xBA, 0xFE, 0xCA]),
        ] {
            var d = magic
            d.append(Data(repeating: 0, count: 32))
            XCTAssertThrowsError(try MachOFatImage.parse(d)) { error in
                XCTAssertEqual(error as? MachOFatImage.FatError, .notFat)
            }
        }
        XCTAssertThrowsError(
            try MachOFatImage.parse(
                Data([0xCF, 0xFA, 0xED, 0xFE])
                    + Data(repeating: 0, count: 32))
        ) { error in
            XCTAssertEqual(error as? MachOFatImage.FatError, .notFat)
        }
    }

    func testSliceTableBoundsAreEnforced() {
        var shortHeader = Data([0xCA, 0xFE, 0xBA, 0xBE])
        shortHeader.append(be32(1))
        shortHeader.append(Data(repeating: 0, count: 8))  // table incomplete
        XCTAssertThrowsError(try MachOFatImage.parse(shortHeader)) { error in
            XCTAssertEqual(error as? MachOFatImage.FatError, .badLayout)
        }

        var zeroSlices = Data([0xCA, 0xFE, 0xBA, 0xBE])
        zeroSlices.append(be32(0))
        zeroSlices.append(Data(repeating: 0, count: 64))
        XCTAssertThrowsError(try MachOFatImage.parse(zeroSlices)) { error in
            XCTAssertEqual(error as? MachOFatImage.FatError, .tooManySlices)
        }

        var tooMany = Data([0xCA, 0xFE, 0xBA, 0xBE])
        tooMany.append(be32(33))
        tooMany.append(Data(repeating: 0, count: 64))
        XCTAssertThrowsError(try MachOFatImage.parse(tooMany)) { error in
            XCTAssertEqual(error as? MachOFatImage.FatError, .tooManySlices)
        }
    }

    func testAbsurdSliceGeometryIsRejected() {
        // Slice offset past the end of the file.
        var pastEnd = Data([0xCA, 0xFE, 0xBA, 0xBE])
        pastEnd.append(be32(1))
        pastEnd.append(be32(0x0100_000C))
        pastEnd.append(be32(0))
        pastEnd.append(be32(9_999))  // offset
        pastEnd.append(be32(16))  // size
        pastEnd.append(be32(0))  // align
        pastEnd.append(Data(repeating: 0, count: 16))
        XCTAssertThrowsError(try MachOFatImage.parse(pastEnd)) { error in
            XCTAssertEqual(error as? MachOFatImage.FatError, .badLayout)
        }

        // Zero-sized slice.
        var zeroSize = pastEnd
        zeroSize.replaceSubrange(16..<20, with: be32(0))  // offset -> 0
        zeroSize.replaceSubrange(20..<24, with: be32(0))  // size -> 0
        XCTAssertThrowsError(try MachOFatImage.parse(zeroSize)) { error in
            XCTAssertEqual(error as? MachOFatImage.FatError, .badLayout)
        }

        // Alignment beyond the supported shift range.
        var badAlign = Data([0xCA, 0xFE, 0xBA, 0xBE])
        badAlign.append(be32(1))
        badAlign.append(be32(0x0100_000C))
        badAlign.append(be32(0))
        badAlign.append(be32(8))  // offset 8: inside the table
        badAlign.append(be32(4))  // size 4
        badAlign.append(be32(31))  // align >= 31
        badAlign.append(Data(repeating: 0, count: 32))
        XCTAssertThrowsError(try MachOFatImage.parse(badAlign)) { error in
            XCTAssertEqual(error as? MachOFatImage.FatError, .badLayout)
        }
    }

    // MARK: - reassemble round trip

    func testReassembleParsesBackToTheSameSlices() throws {
        let first = thinPayload(tag: 0x11, size: 80)
        let second = thinPayload(tag: 0x22, size: 64)
        let patches = [
            MachOFatImage.SlicePatch(
                cputype: 0x0100_000C, cpusubtype: 0,
                align: 14, data: first),
            MachOFatImage.SlicePatch(
                cputype: 0x0000_000C, cpusubtype: 9,
                align: 14, data: second),
        ]
        let rebuilt = try MachOFatImage.reassemble(patches)
        XCTAssertEqual([UInt8](rebuilt.prefix(4)), [0xCA, 0xFE, 0xBA, 0xBE])

        let reparsed = try MachOFatImage.parse(rebuilt)
        XCTAssertEqual(reparsed.count, 2)
        XCTAssertEqual(reparsed[0].data, first)
        XCTAssertEqual(reparsed[1].data, second)
        XCTAssertEqual(reparsed[0].cputype, 0x0100_000C)
        XCTAssertEqual(reparsed[1].cpusubtype, 9)
    }

    func testReassembleRejectsEmptyAndOversizedPatchSets() {
        XCTAssertThrowsError(try MachOFatImage.reassemble([])) { error in
            XCTAssertEqual(error as? MachOFatImage.FatError, .badLayout)
        }
        let many = Array(
            repeating: MachOFatImage.SlicePatch(
                cputype: 1, cpusubtype: 0, align: 0, data: Data([1])), count: 33)
        XCTAssertThrowsError(try MachOFatImage.reassemble(many)) { error in
            XCTAssertEqual(error as? MachOFatImage.FatError, .tooManySlices)
        }
    }

    func testUnsupportedMagicNeverReachesSlicePatching() {
        // The refusal path is what protects the bundle: a non-fat input
        // must not produce a container at all.
        XCTAssertThrowsError(try MachOFatImage.parse(Data("not a fat file".utf8)))
    }
}
