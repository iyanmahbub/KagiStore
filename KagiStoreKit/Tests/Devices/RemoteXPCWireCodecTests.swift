//
//  RemoteXPCWireCodecTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteXPCWireCodecTests: XCTestCase {
    func testHTTP2FrameRoundTripsAndPreservesStreamIdentifier() throws {
        let frame = RemoteXPCHTTP2Frame(
            type: 0,
            flags: 1,
            streamIdentifier: 3,
            payload: Data([1, 2, 3, 4]))
        let encoded = try RemoteXPCHTTP2FrameCodec.encode(frame)
        var decoder = RemoteXPCHTTP2FrameCodec()
        try decoder.append(encoded.prefix(5))
        XCTAssertNil(try decoder.nextFrame())
        try decoder.append(encoded.dropFirst(5))
        XCTAssertEqual(try decoder.nextFrame(), frame)
        XCTAssertEqual(decoder.bufferedByteCount, 0)
    }

    func testHTTP2DecoderHandlesMultipleFramesInOneRead() throws {
        let first = RemoteXPCHTTP2Frame(type: 4, flags: 0, streamIdentifier: 0, payload: Data())
        let second = RemoteXPCHTTP2Frame(type: 0, flags: 1, streamIdentifier: 1, payload: Data([9]))
        let bytes = try RemoteXPCHTTP2FrameCodec.encode(first)
            + RemoteXPCHTTP2FrameCodec.encode(second)
        var decoder = RemoteXPCHTTP2FrameCodec()
        try decoder.append(bytes)
        XCTAssertEqual(try decoder.nextFrame(), first)
        XCTAssertEqual(try decoder.nextFrame(), second)
        XCTAssertNil(try decoder.nextFrame())
    }

    func testHTTP2DecoderRejectsReservedStreamBit() throws {
        var bytes = Data([0, 0, 0, 0, 0, 0x80, 0, 0, 0])
        var decoder = RemoteXPCHTTP2FrameCodec()
        try decoder.append(bytes)
        XCTAssertThrowsError(try decoder.nextFrame())
        bytes.removeAll()
    }

    func testHTTP2DecoderRejectsOversizeFrame() throws {
        let frame = RemoteXPCHTTP2Frame(type: 0, flags: 0, streamIdentifier: 1,
                                        payload: Data(repeating: 0, count: 32))
        var decoder = RemoteXPCHTTP2FrameCodec()
        try decoder.append(try RemoteXPCHTTP2FrameCodec.encode(frame))
        XCTAssertThrowsError(try decoder.nextFrame(maximumFrameSize: 16))
    }

    func testRemoteXPCMessageRoundTrips() throws {
        let message = RemoteXPCMessageEnvelope(
            flags: 0x0001_0001,
            messageIdentifier: 42,
            body: RemoteXPCMessageCodec.makeObjectHeader() + Data([0xF0, 0, 0, 0]))
        let encoded = try RemoteXPCMessageCodec.encode(message)
        XCTAssertEqual(try RemoteXPCMessageCodec.decode(encoded), message)
    }

    func testRemoteXPCMessageRejectsBadMagicAndTrailingBytes() throws {
        let message = RemoteXPCMessageEnvelope(flags: 1, messageIdentifier: 1, body: Data([1]))
        var encoded = try RemoteXPCMessageCodec.encode(message)
        encoded[0] ^= 0xff
        XCTAssertThrowsError(try RemoteXPCMessageCodec.decode(encoded))
        encoded = try RemoteXPCMessageCodec.encode(message)
        encoded.append(0)
        XCTAssertThrowsError(try RemoteXPCMessageCodec.decode(encoded))
    }

    func testRemoteXPCObjectHeaderRequiresSupportedVersion() throws {
        var header = RemoteXPCMessageCodec.makeObjectHeader()
        try RemoteXPCMessageCodec.validateObjectHeader(header)
        header[4] = 6
        XCTAssertThrowsError(try RemoteXPCMessageCodec.validateObjectHeader(header))
    }
}


    func testRemoteXPCDecoderAcceptsEmptyChannelControlWrapper() throws {
        var bytes = Data()
        appendLittleEndian(RemoteXPCMessageCodec.messageMagic, to: &bytes)
        appendLittleEndian(UInt32(0x1), to: &bytes)
        appendLittleEndian(UInt64(0), to: &bytes)
        appendLittleEndian(UInt64(0), to: &bytes)

        let envelope = try RemoteXPCMessageCodec.decode(bytes)
        XCTAssertEqual(envelope.flags, 1)
        XCTAssertEqual(envelope.messageIdentifier, 0)
        XCTAssertTrue(envelope.body.isEmpty)

        var streamDecoder = RemoteXPCMessageStreamDecoder()
        try streamDecoder.append(bytes)
        XCTAssertEqual(try streamDecoder.nextMessage(), envelope)
        XCTAssertNil(try streamDecoder.nextMessage())
    }

    private func appendLittleEndian<T: FixedWidthInteger>(
        _ value: T, to data: inout Data
    ) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
