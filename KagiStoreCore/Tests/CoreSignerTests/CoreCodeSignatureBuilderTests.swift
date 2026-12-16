// Copyright (c) KagiStore. All rights reserved.

import CoreSigner
import Foundation
import XCTest

final class CoreCodeSignatureBuilderTests: XCTestCase {
    func testSignsExistingUniversalMachOWithPerSliceCodeDirectories() throws {
        let builder = CoreCodeSignatureBuilder(cmsSigner: FixtureCMSSigner())
        let request = CoreCodeSignatureBuilder.Request(
            identifier: "org.example.app",
            specialSlotContents: [:],
            pkcs12: Data([0x01]),
            passphrase: "fixture"
        )
        let result = try builder.signingExistingMachO(universalMachO(), request: request)

        XCTAssertEqual(result.count, 1_168)
        let firstSignature = Data(result[96..<608])
        let secondSignature = Data(result[656..<1_168])
        XCTAssertEqual(firstSignature, secondSignature)
        let firstSlot = try MachOCodeSignatureRewriter.signatureSlot(in: Data(result[48..<608]))
        XCTAssertEqual(firstSlot.offset, 48)
        XCTAssertEqual(firstSlot.capacity, 512)
    }

    func testRejectsMismatchedSpecialSlotBeforeSigning() {
        let builder = CoreCodeSignatureBuilder(cmsSigner: FixtureCMSSigner())
        let embeddedEntitlements = blob(magic: 0xfade7171, payload: Data("<plist/>".utf8))
        let differentEntitlements = blob(magic: 0xfade7171, payload: Data("<plist><dict/></plist>".utf8))

        XCTAssertThrowsError(try builder.build(
            executable: Data("macho".utf8),
            identifier: "org.example.app",
            specialSlotContents: [5: differentEntitlements],
            entitlementsBlob: embeddedEntitlements,
            pkcs12: Data("invalid".utf8),
            passphrase: ""
        )) { error in
            XCTAssertEqual(error as? CoreCodeSignatureBuilder.BuildError, .codeDirectorySlotMismatch(5))
        }
    }

    func testRejectsMalformedEntitlementsBlobBeforeSigning() {
        let builder = CoreCodeSignatureBuilder(cmsSigner: FixtureCMSSigner())
        let malformed = Data([0xfa, 0xde, 0x71, 0x71, 0, 0, 0, 40, 1, 2])

        XCTAssertThrowsError(try builder.build(
            executable: Data("macho".utf8),
            identifier: "org.example.app",
            specialSlotContents: [5: malformed],
            entitlementsBlob: malformed,
            pkcs12: Data("invalid".utf8),
            passphrase: ""
        )) { error in
            XCTAssertEqual(error as? CoreCodeSignatureBuilder.BuildError, .malformedBlob(5))
        }
    }

    func testPropagatesCMSFailureInsteadOfReturningUnsignedBlob() {
        XCTAssertThrowsError(try CoreCodeSignatureBuilder(cmsSigner: FailingCMSSigner()).build(
            executable: Data("macho".utf8),
            identifier: "org.example.app",
            specialSlotContents: [:],
            pkcs12: Data("not a p12".utf8),
            passphrase: "wrong"
        )) { error in
            XCTAssertEqual(error as? CoreCodeSignatureBuilder.BuildError, .cmsSigningFailed)
        }
    }

    func testMachOSigningFailsClosedWhenCMSSigningFails() {
        let request = CoreCodeSignatureBuilder.Request(
            identifier: "org.example.app",
            specialSlotContents: [:],
            pkcs12: Data("not a p12".utf8),
            passphrase: "wrong"
        )
        XCTAssertThrowsError(try CoreCodeSignatureBuilder(cmsSigner: FailingCMSSigner()).signingExistingMachO(
            signedThinMachO(),
            request: request
        )) { error in
            XCTAssertEqual(error as? CoreCodeSignatureBuilder.BuildError, .cmsSigningFailed)
        }
    }

    private func signedThinMachO() -> Data {
        var bytes = [UInt8](repeating: 0, count: 128)
        bytes.replaceSubrange(0..<4, with: [0xcf, 0xfa, 0xed, 0xfe])
        writeLittleEndianUInt32(2, into: &bytes, at: 12)
        writeLittleEndianUInt32(1, into: &bytes, at: 16)
        writeLittleEndianUInt32(16, into: &bytes, at: 20)
        writeLittleEndianUInt32(0x1d, into: &bytes, at: 32)
        writeLittleEndianUInt32(16, into: &bytes, at: 36)
        writeLittleEndianUInt32(48, into: &bytes, at: 40)
        writeLittleEndianUInt32(80, into: &bytes, at: 44)
        return Data(bytes)
    }

    private func writeLittleEndianUInt32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }

    private func universalMachO() -> Data {
        let sliceA = signedThinMachO(signatureCapacity: 512)
        let sliceB = signedThinMachO(signatureCapacity: 512)
        var bytes = [UInt8](repeating: 0, count: 1_168)
        bytes.replaceSubrange(0..<4, with: [0xca, 0xfe, 0xba, 0xbe])
        writeBigEndianUInt32(2, into: &bytes, at: 4)
        writeBigEndianUInt32(0x0100000c, into: &bytes, at: 8)
        writeBigEndianUInt32(0, into: &bytes, at: 12)
        writeBigEndianUInt32(48, into: &bytes, at: 16)
        writeBigEndianUInt32(560, into: &bytes, at: 20)
        writeBigEndianUInt32(2, into: &bytes, at: 24)
        writeBigEndianUInt32(0x01000007, into: &bytes, at: 28)
        writeBigEndianUInt32(0, into: &bytes, at: 32)
        writeBigEndianUInt32(608, into: &bytes, at: 36)
        writeBigEndianUInt32(560, into: &bytes, at: 40)
        writeBigEndianUInt32(2, into: &bytes, at: 44)
        bytes.replaceSubrange(48..<608, with: sliceA)
        bytes.replaceSubrange(608..<1_168, with: sliceB)
        return Data(bytes)
    }

    private func signedThinMachO(signatureCapacity: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 48 + Int(signatureCapacity))
        bytes.replaceSubrange(0..<4, with: [0xcf, 0xfa, 0xed, 0xfe])
        writeLittleEndianUInt32(2, into: &bytes, at: 12)
        writeLittleEndianUInt32(1, into: &bytes, at: 16)
        writeLittleEndianUInt32(16, into: &bytes, at: 20)
        writeLittleEndianUInt32(0x1d, into: &bytes, at: 32)
        writeLittleEndianUInt32(16, into: &bytes, at: 36)
        writeLittleEndianUInt32(48, into: &bytes, at: 40)
        writeLittleEndianUInt32(signatureCapacity, into: &bytes, at: 44)
        return Data(bytes)
    }

    private func writeBigEndianUInt32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value >> 24)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value)
    }

    private func writeLittleEndianUInt32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }

    private func blob(magic: UInt32, payload: Data) -> Data {
        let length = UInt32(payload.count + 8)
        return Data([
            UInt8(truncatingIfNeeded: magic >> 24),
            UInt8(truncatingIfNeeded: magic >> 16),
            UInt8(truncatingIfNeeded: magic >> 8),
            UInt8(truncatingIfNeeded: magic),
            UInt8(truncatingIfNeeded: length >> 24),
            UInt8(truncatingIfNeeded: length >> 16),
            UInt8(truncatingIfNeeded: length >> 8),
            UInt8(truncatingIfNeeded: length)
        ] + payload)
    }
}

private struct FixtureCMSSigner: CoreDetachedCMSSigning {
    func createDetachedCMSSignature(for content: Data, pkcs12: Data, passphrase: String) throws -> Data {
        Data([0x30, 0x00])
    }
}

private struct FailingCMSSigner: CoreDetachedCMSSigning {
    func createDetachedCMSSignature(for content: Data, pkcs12: Data, passphrase: String) throws -> Data {
        throw CoreCodeSignatureBuilder.BuildError.cmsSigningFailed
    }
}
