//
//  RemoteXPCMessageStreamDecoderTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteXPCMessageStreamDecoderTests: XCTestCase {
    func testPartialMessageIsRetainedUntilComplete() throws {
        let message = RemoteXPCMessageEnvelope(flags: 2, messageIdentifier: 17, body: Data([1, 2, 3]))
        let bytes = try RemoteXPCMessageCodec.encode(message)
        var decoder = RemoteXPCMessageStreamDecoder()
        try decoder.append(Data(bytes.prefix(10)))
        XCTAssertNil(try decoder.nextMessage())
        try decoder.append(Data(bytes.dropFirst(10)))
        XCTAssertEqual(try decoder.nextMessage(), message)
        XCTAssertEqual(decoder.bufferedByteCount, 0)
    }

    func testCoalescedMessagesAreReturnedIndividually() throws {
        let first = RemoteXPCMessageEnvelope(flags: 1, messageIdentifier: 1, body: Data([0x11]))
        let second = RemoteXPCMessageEnvelope(flags: 3, messageIdentifier: 2, body: Data([0x22, 0x23]))
        var bytes = try RemoteXPCMessageCodec.encode(first)
        bytes.append(try RemoteXPCMessageCodec.encode(second))
        var decoder = RemoteXPCMessageStreamDecoder()
        try decoder.append(bytes)
        XCTAssertEqual(try decoder.nextMessage(), first)
        XCTAssertEqual(try decoder.nextMessage(), second)
        XCTAssertNil(try decoder.nextMessage())
    }

    func testDecodesObjectGraphThroughIncrementalMessageStream() throws {
        let object = RemoteXPCValue.dictionary(["MessageType": .string("Handshake")])
        let body = try RemoteXPCObjectCodec.encode(object)
        let message = RemoteXPCMessageEnvelope(flags: 0x101, messageIdentifier: 9, body: body)
        var decoder = RemoteXPCMessageStreamDecoder()
        try decoder.append(try RemoteXPCMessageCodec.encode(message))
        let decoded = try XCTUnwrap(decoder.nextObjectMessage())
        XCTAssertEqual(decoded.flags, 0x101)
        XCTAssertEqual(decoded.messageIdentifier, 9)
        XCTAssertEqual(decoded.object, object)
    }

    func testInvalidMagicPoisonsDecoder() throws {
        var decoder = RemoteXPCMessageStreamDecoder()
        var bytes = Data(repeating: 0, count: RemoteXPCMessageCodec.messageHeaderByteCount)
        bytes[0] = 0xff
        try decoder.append(bytes)
        XCTAssertThrowsError(try decoder.nextMessage())
        XCTAssertThrowsError(try decoder.append(Data([1])))
    }

    func testEmptyControlWrappersAreAcceptedAndOversizedBodiesRejected() throws {
        var empty = RemoteXPCMessageStreamDecoder()
        var emptyBytes = Data()
        appendLE(RemoteXPCMessageCodec.messageMagic, to: &emptyBytes)
        appendLE(UInt32(0), to: &emptyBytes)
        appendLE(UInt64(0), to: &emptyBytes)
        appendLE(UInt64(1), to: &emptyBytes)
        try empty.append(emptyBytes)
        let emptyEnvelope = try XCTUnwrap(empty.nextMessage())
        XCTAssertTrue(emptyEnvelope.body.isEmpty)
        XCTAssertNil(try empty.nextMessage())

        var oversized = RemoteXPCMessageStreamDecoder()
        var oversizedBytes = Data()
        appendLE(RemoteXPCMessageCodec.messageMagic, to: &oversizedBytes)
        appendLE(UInt32(0), to: &oversizedBytes)
        appendLE(UInt64(RemoteXPCMessageCodec.maximumBodyByteCount + 1), to: &oversizedBytes)
        appendLE(UInt64(1), to: &oversizedBytes)
        try oversized.append(oversizedBytes)
        XCTAssertThrowsError(try oversized.nextMessage())
    }

    private func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
