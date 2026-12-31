//
//  RemoteXPCObjectCodecTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteXPCObjectCodecTests: XCTestCase {
    func testRoundTripsNestedDictionaryAndSupportedPrimitiveTypes() throws {
        let identifier = UUID(uuidString: "12345678-1234-5678-9ABC-DEF012345678")!
        let value = RemoteXPCValue.dictionary([
            "array": .array([.null, .bool(true), .int64(-42), .uint64(42)]),
            "bytes": .data(Data([0, 1, 2, 3, 4])),
            "date": .dateNanoseconds(1_234_567_890),
            "double": .double(3.25),
            "nested": .dictionary(["enabled": .bool(false), "label": .string("KagiStore")]),
            "uuid": .uuid(identifier),
        ])
        let encoded = try RemoteXPCObjectCodec.encode(value)
        XCTAssertEqual(try RemoteXPCObjectCodec.decode(encoded), value)
    }

    func testSimpleDictionaryMatchesVersionFiveWireLayout() throws {
        let encoded = try RemoteXPCObjectCodec.encode(
            .dictionary(["k": .string("v")]))
        let expected = Data([
            0x42, 0x37, 0x13, 0x42, 0x05, 0x00, 0x00, 0x00,
            0x00, 0xf0, 0x00, 0x00, 0x14, 0x00, 0x00, 0x00,
            0x01, 0x00, 0x00, 0x00,
            0x6b, 0x00, 0x00, 0x00,
            0x00, 0x90, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00,
            0x76, 0x00, 0x00, 0x00,
        ])
        XCTAssertEqual(encoded, expected)
    }

    func testArrayLengthExcludesSeparateElementCountField() throws {
        let encoded = try RemoteXPCObjectCodec.encode(.array([.string("v")]))
        let expected = Data([
            0x42, 0x37, 0x13, 0x42, 0x05, 0x00, 0x00, 0x00,
            0x00, 0xe0, 0x00, 0x00, 0x0c, 0x00, 0x00, 0x00,
            0x01, 0x00, 0x00, 0x00,
            0x00, 0x90, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00,
            0x76, 0x00, 0x00, 0x00,
        ])
        XCTAssertEqual(encoded, expected)
        XCTAssertEqual(try RemoteXPCObjectCodec.decode(encoded), .array([.string("v")]))
    }

    func testMessageEnvelopeRoundTripIncludesFlagsAndIdentifier() throws {
        let value = RemoteXPCValue.dictionary(["MessageType": .string("Handshake")])
        let bytes = try RemoteXPCObjectCodec.encodeMessage(
            value, flags: 0x101, messageIdentifier: 77)
        let decoded = try RemoteXPCObjectCodec.decodeMessage(bytes)
        XCTAssertEqual(decoded.flags, 0x101)
        XCTAssertEqual(decoded.messageIdentifier, 77)
        XCTAssertEqual(decoded.value, value)
    }

    func testFileTransferDescriptorRoundTripsTransferIdentifierAndSize() throws {
        let descriptor = RemoteXPCValue.fileTransfer(identifier: 5, byteCount: 12_345)
        let encoded = try RemoteXPCObjectCodec.encode(descriptor)
        XCTAssertEqual(try RemoteXPCObjectCodec.decode(encoded), descriptor)
    }

    func testDictionaryEncodingIsDeterministic() throws {
        let first = RemoteXPCValue.dictionary(["z": .uint64(1), "a": .string("one")])
        let second = RemoteXPCValue.dictionary(["a": .string("one"), "z": .uint64(1)])
        XCTAssertEqual(try RemoteXPCObjectCodec.encode(first), try RemoteXPCObjectCodec.encode(second))
    }

    func testRejectsBadObjectHeaderAndTrailingBytes() throws {
        var bytes = try RemoteXPCObjectCodec.encode(.null)
        bytes[0] = 0
        XCTAssertThrowsError(try RemoteXPCObjectCodec.decode(bytes))

        var trailing = try RemoteXPCObjectCodec.encode(.null)
        trailing.append(0)
        XCTAssertThrowsError(try RemoteXPCObjectCodec.decode(trailing))
    }

    func testRejectsNonFiniteDoubleAndEmbeddedNullString() {
        XCTAssertThrowsError(try RemoteXPCObjectCodec.encode(.double(.infinity)))
        XCTAssertThrowsError(try RemoteXPCObjectCodec.encode(.string("bad\0value")))
    }

    func testRejectsUnsupportedTypeAndNonZeroPadding() throws {
        var unsupported = Data()
        appendLE(RemoteXPCMessageCodec.objectMagic, to: &unsupported)
        appendLE(RemoteXPCMessageCodec.objectVersion, to: &unsupported)
        appendLE(UInt32(0x0000_6000), to: &unsupported)
        XCTAssertThrowsError(try RemoteXPCObjectCodec.decode(unsupported))

        var badPadding = Data()
        appendLE(RemoteXPCMessageCodec.objectMagic, to: &badPadding)
        appendLE(RemoteXPCMessageCodec.objectVersion, to: &badPadding)
        appendLE(UInt32(0x0000_2000), to: &badPadding)
        badPadding.append(contentsOf: [1, 1, 0, 0])
        XCTAssertThrowsError(try RemoteXPCObjectCodec.decode(badPadding))
    }

    func testRejectsDuplicateDictionaryKeys() throws {
        var payload = Data()
        appendLE(UInt32(2), to: &payload)
        appendKey("x", to: &payload)
        appendLE(UInt32(0x0000_1000), to: &payload)
        appendKey("x", to: &payload)
        appendLE(UInt32(0x0000_1000), to: &payload)

        var bytes = Data()
        appendLE(RemoteXPCMessageCodec.objectMagic, to: &bytes)
        appendLE(RemoteXPCMessageCodec.objectVersion, to: &bytes)
        appendLE(UInt32(0x0000_f000), to: &bytes)
        appendLE(UInt32(payload.count), to: &bytes)
        bytes.append(payload)
        XCTAssertThrowsError(try RemoteXPCObjectCodec.decode(bytes))
    }

    private func appendKey(_ value: String, to data: inout Data) {
        data.append(contentsOf: value.utf8)
        data.append(0)
        while !data.count.isMultiple(of: 4) { data.append(0) }
    }

    private func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
