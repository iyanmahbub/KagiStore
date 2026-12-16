// Copyright (c) KagiStore. All rights reserved.

import CoreSigner
import Foundation
import XCTest

final class MachOCodeSignatureRewriterTests: XCTestCase {
    func testReplacesSignatureAndUpdatesDeclaredLength() throws {
        let input = signedThinMachO(signatureCapacity: 80)
        let signature = Data([0xfa, 0xde, 0x0c, 0xc0, 0, 0, 0, 12, 0, 0, 0, 0])

        let output = try MachOCodeSignatureRewriter.replacingSignature(in: input, with: signature)

        let slot = try MachOCodeSignatureRewriter.signatureSlot(in: output)
        XCTAssertEqual(slot.offset, 48)
        XCTAssertEqual(slot.capacity, 80)
        XCTAssertEqual(Array(output[48..<60]), Array(signature))
        XCTAssertEqual(Array(output[60..<128]), [UInt8](repeating: 0, count: 68))
        XCTAssertEqual(readLittleEndianUInt32(output, at: 44), UInt32(signature.count))
    }

    func testRecoversReservedTailAfterDeclaredSignatureLengthWasReduced() throws {
        let signature = Data([0xfa, 0xde, 0x0c, 0xc0, 0, 0, 0, 12, 0, 0, 0, 0])
        let previouslySigned = try MachOCodeSignatureRewriter.replacingSignature(
            in: signedThinMachO(signatureCapacity: 80),
            with: signature
        )
        let slot = try MachOCodeSignatureRewriter.signatureSlot(in: previouslySigned)

        XCTAssertEqual(slot.offset, 48)
        XCTAssertEqual(slot.capacity, 80)
    }

    func testRejectsSignatureLargerThanExistingReservedRegion() {
        let input = signedThinMachO(signatureCapacity: 16)
        let signature = Data(repeating: 0xA5, count: 17)

        XCTAssertThrowsError(try MachOCodeSignatureRewriter.replacingSignature(in: input, with: signature)) { error in
            XCTAssertEqual(
                error as? MachOCodeSignatureRewriter.RewriteError,
                .signatureDoesNotFit(existingCapacity: 16, required: 17)
            )
        }
    }

    func testReplacesEveryReservedSlotInUniversalMachOWithoutMovingSlices() throws {
        let fat = universalMachO()
        let signature = Data([0xfa, 0xde, 0x0c, 0xc0, 0, 0, 0, 12, 0, 0, 0, 0])

        let output = try MachOCodeSignatureRewriter.replacingSignature(in: fat, with: signature)

        XCTAssertEqual(output.count, fat.count)
        XCTAssertEqual(Array(output[48 + 48..<(48 + 60)]), Array(signature))
        XCTAssertEqual(Array(output[176 + 48..<(176 + 60)]), Array(signature))
        XCTAssertEqual(readBigEndianUInt32(output, at: 8 + 8), 48)
        XCTAssertEqual(readBigEndianUInt32(output, at: 8 + 12), 128)
        XCTAssertEqual(readBigEndianUInt32(output, at: 8 + 20 + 8), 176)
        XCTAssertEqual(readBigEndianUInt32(output, at: 8 + 20 + 12), 128)
    }

    private func universalMachO() -> Data {
        let sliceA = signedThinMachO(signatureCapacity: 80)
        let sliceB = signedThinMachO(signatureCapacity: 80)
        var bytes = [UInt8](repeating: 0, count: 304)
        bytes.replaceSubrange(0..<4, with: [0xca, 0xfe, 0xba, 0xbe])
        writeBigEndianUInt32(2, into: &bytes, at: 4)
        writeBigEndianUInt32(0x0100000c, into: &bytes, at: 8)
        writeBigEndianUInt32(0, into: &bytes, at: 12)
        writeBigEndianUInt32(48, into: &bytes, at: 16)
        writeBigEndianUInt32(128, into: &bytes, at: 20)
        writeBigEndianUInt32(2, into: &bytes, at: 24)
        writeBigEndianUInt32(0x01000007, into: &bytes, at: 28)
        writeBigEndianUInt32(0, into: &bytes, at: 32)
        writeBigEndianUInt32(176, into: &bytes, at: 36)
        writeBigEndianUInt32(128, into: &bytes, at: 40)
        writeBigEndianUInt32(2, into: &bytes, at: 44)
        bytes.replaceSubrange(48..<176, with: sliceA)
        bytes.replaceSubrange(176..<304, with: sliceB)
        return Data(bytes)
    }

    private func readBigEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
        let bytes = Array(data[offset..<(offset + 4)])
        return (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
    }

    private func writeBigEndianUInt32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value >> 24)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value)
    }

    private func signedThinMachO(signatureCapacity: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 128)
        bytes.replaceSubrange(0..<4, with: [0xcf, 0xfa, 0xed, 0xfe]) // MH_MAGIC_64, little-endian
        writeLittleEndianUInt32(2, into: &bytes, at: 12) // MH_EXECUTE
        writeLittleEndianUInt32(1, into: &bytes, at: 16) // ncmds
        writeLittleEndianUInt32(16, into: &bytes, at: 20) // sizeofcmds
        writeLittleEndianUInt32(0x1d, into: &bytes, at: 32) // LC_CODE_SIGNATURE
        writeLittleEndianUInt32(16, into: &bytes, at: 36) // cmdsize
        writeLittleEndianUInt32(48, into: &bytes, at: 40) // dataoff
        writeLittleEndianUInt32(signatureCapacity, into: &bytes, at: 44) // datasize
        return Data(bytes)
    }

    private func readLittleEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
        let bytes = Array(data[offset..<(offset + 4)])
        return UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
    }

    private func writeLittleEndianUInt32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }
}
