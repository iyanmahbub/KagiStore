//
//  RemotePairingFrameTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Frames built from the control channel's published shape.
///
/// None of these are device captures. They are documents written to the layout the
/// channel defines, so a change in that layout breaks a test instead of a device.
final class RemotePairingFrameTests: XCTestCase {

    private func frame(_ json: String) -> Data {
        let body = Data(json.utf8)
        var out = RemotePairingEnvelope.marker
        out.append(UInt8((body.count >> 8) & 0xff))
        out.append(UInt8(body.count & 0xff))
        out.append(body)
        return out
    }

    private let deviceResponse = """
        {"originatedBy":"device","response":{"_1":{"handshake":{"_0":\
        {"deviceOptions":{"allowsPairSetup":true},"peerDeviceInfo":{"name":"Test iPhone","model":"iPhone17,1"},\
        "wireProtocolVersion":26}}}},"sequenceNumber":0}
        """

    private func pairingDataFrame(state: UInt8, key: Data?, error: UInt8?, sequence: Int = 1) -> Data {
        var tlv: [UInt8] = [0x06, 0x01, state]
        if let key {
            tlv.append(contentsOf: [0x03, UInt8(key.count)])
            tlv.append(contentsOf: [UInt8](key))
        }
        if let error {
            tlv.append(contentsOf: [0x07, 0x01, error])
        }
        let encoded = Data(tlv).base64EncodedString()
        let json = """
            {"originatedBy":"device","sequenceNumber":\(sequence),"message":{"plain":{"_0":\
            {"event":{"_0":{"pairingData":{"_0":{"data":"\(encoded)","kind":"verifyManualPairing"}}}}}}}}
            """
        return frame(json)
    }

    // MARK: - Outbound

    func testTheHostHandshakeIsTheFrameTheChannelExpects() throws {
        let envelope = try RemotePairingHandshakeRequest.envelope(sequenceNumber: 0)
        let expectedBody = """
            {"originatedBy":"host","request":{"_0":{"handshake":{"_0":\
            {"hostOptions":{"attemptPairVerify":false},"wireProtocolVersion":19}}}},"sequenceNumber":0}
            """
        XCTAssertEqual(String(decoding: envelope.body, as: UTF8.self), expectedBody)
        XCTAssertEqual(envelope.frame(), frame(expectedBody))
        XCTAssertEqual(envelope.sequenceNumber, 0)
        XCTAssertEqual(envelope.origin, .host)
    }

    func testTheAnnouncedVersionIsTheOneTheChannelUses() {
        XCTAssertEqual(RemotePairingHandshakeRequest.announcedWireProtocolVersion, 19)
        XCTAssertEqual(RemotePairingHandshakeRequest.method, "handshake")
    }

    // MARK: - Inbound

    func testADeviceHandshakeResponseIsRead() throws {
        let envelope = try RemotePairingEnvelope(body: Data(deviceResponse.utf8))
        XCTAssertEqual(envelope.origin, .device)
        XCTAssertEqual(envelope.sequenceNumber, 0)
        let handshake = try XCTUnwrap(envelope.handshake)
        XCTAssertEqual(handshake.wireProtocolVersion, 26)
        XCTAssertEqual(handshake.peerName, "Test iPhone")
        XCTAssertEqual(handshake.peerModel, "iPhone17,1")
        XCTAssertEqual(handshake.allowsPairSetup, true)
        XCTAssertNil(handshake.attemptPairVerify)
    }

    func testABodyWithoutASequenceIsRefused() {
        do {
            _ = try RemotePairingEnvelope(body: Data("{\"originatedBy\":\"device\"}".utf8))
        } catch let error as RemotePairingWireError {
            XCTAssertEqual(error, .missingField("sequenceNumber"))
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testAFrameWithoutTheMarkerIsRefused() {
        var decoder = RemotePairingFrameDecoder()
        decoder.append(Data("NotRPPairing...".utf8))
        XCTAssertThrowsError(try decoder.next()) { error in
            XCTAssertEqual(error as? RemotePairingWireError, .badMagic)
        }
    }

    func testAnEmptyBodyIsRefused() {
        XCTAssertThrowsError(try RemotePairingEnvelope(body: Data())) { error in
            XCTAssertEqual(error as? RemotePairingWireError, .emptyBody)
        }
    }

    func testABodyThatIsNotJSONIsRefused() {
        XCTAssertThrowsError(try RemotePairingEnvelope(body: Data("nope".utf8))) { error in
            XCTAssertEqual(error as? RemotePairingWireError, .malformedJSON("not JSON"))
        }
    }

    func testABodyThatIsNotAnObjectIsRefused() {
        XCTAssertThrowsError(try RemotePairingEnvelope(body: Data("[1,2]".utf8))) { error in
            XCTAssertEqual(
                error as? RemotePairingWireError, .malformedJSON("the body is not an object"))
        }
    }

    func testAFrameWithoutAnOriginIsRefused() {
        XCTAssertThrowsError(
            try RemotePairingEnvelope(body: Data("{\"sequenceNumber\":0}".utf8))
        ) { error in
            XCTAssertEqual(error as? RemotePairingWireError, .missingField("originatedBy"))
        }
    }

    func testAFractionalSequenceNumberIsRefused() {
        XCTAssertThrowsError(
            try RemotePairingEnvelope(
                body: Data("{\"originatedBy\":\"device\",\"sequenceNumber\":1.5}".utf8))
        ) { error in
            XCTAssertEqual(error as? RemotePairingWireError, .missingField("sequenceNumber"))
        }
    }

    func testANegativeSequenceNumberIsRefused() {
        XCTAssertThrowsError(
            try RemotePairingEnvelope(
                body: Data("{\"originatedBy\":\"device\",\"sequenceNumber\":-1}".utf8))
        ) { error in
            XCTAssertEqual(error as? RemotePairingWireError, .missingField("sequenceNumber"))
        }
    }

    func testATruncatedFrameIsNotADecodedFrame() throws {
        let bytes = frame(deviceResponse)
        var decoder = RemotePairingFrameDecoder()
        decoder.append(bytes.dropLast(10))
        XCTAssertNil(try decoder.next())
        XCTAssertEqual(decoder.bufferedByteCount, bytes.count - 10)
        decoder.append(bytes.suffix(10))
        XCTAssertNotNil(try decoder.next())
    }

    func testAFrameDeliveredOneByteAtATimeIsReadOnce() throws {
        let bytes = frame(deviceResponse)
        var decoder = RemotePairingFrameDecoder()
        var seen: [RemotePairingEnvelope] = []
        for byte in bytes {
            decoder.append(Data([byte]))
            if let envelope = try decoder.next() { seen.append(envelope) }
        }
        XCTAssertEqual(seen.count, 1)
        XCTAssertEqual(decoder.bufferedByteCount, 0)
    }

    func testTwoFramesInOneReadAreBothRead() throws {
        let first = frame(deviceResponse)
        let second = frame(
            "{\"originatedBy\":\"device\",\"sequenceNumber\":1,\"message\":{\"plain\":{\"_0\":{}}}}")
        var decoder = RemotePairingFrameDecoder()
        decoder.append(first + second)
        XCTAssertEqual(try decoder.next()?.sequenceNumber, 0)
        XCTAssertEqual(try decoder.next()?.sequenceNumber, 1)
        XCTAssertNil(try decoder.next())
    }
    func testBufferOverflowPoisonsDecoderInsteadOfTruncatingStream() {
        var decoder = RemotePairingFrameDecoder()
        let oversized = Data(
            repeating: 0x41, count: RemotePairingFrameDecoder.maximumBufferedByteCount + 1)
        decoder.append(oversized)
        XCTAssertTrue(decoder.hasFailed)
        XCTAssertEqual(decoder.bufferedByteCount, 0)
        XCTAssertThrowsError(try decoder.next()) { error in
            XCTAssertEqual(error as? RemotePairingWireError, .bufferLimitExceeded)
        }
        decoder.append(frame(deviceResponse))
        XCTAssertThrowsError(try decoder.next()) { error in
            XCTAssertEqual(error as? RemotePairingWireError, .bufferLimitExceeded)
        }
    }

    func testExplicitResetAllowsACompleteFrameAfterOverflow() throws {
        var decoder = RemotePairingFrameDecoder()
        decoder.append(
            Data(
                repeating: 0x41, count: RemotePairingFrameDecoder.maximumBufferedByteCount + 1))
        XCTAssertThrowsError(try decoder.next())
        decoder.reset()
        XCTAssertFalse(decoder.hasFailed)
        decoder.append(frame(deviceResponse))
        XCTAssertEqual(try decoder.next()?.sequenceNumber, 0)
    }

    // MARK: - Pairing data

    func testPairingDataCarriesAStateAndAPublicKey() throws {
        let key = Data(repeating: 0x09, count: 32)
        let envelope = try RemotePairingEnvelope(body: pairingDataFrame(state: 2, key: key, error: nil))
        let data = try XCTUnwrap(envelope.pairingData)
        XCTAssertEqual(data.kind, "verifyManualPairing")
        let parsed = try RemotePairingPairingData(tlv: [UInt8](data.bytes))
        XCTAssertEqual(parsed.state, 2)
        XCTAssertEqual(parsed.publicKey, key)
        XCTAssertNil(parsed.errorCode)
    }

    func testPairingDataCarriesAnErrorCode() throws {
        let envelope = try RemotePairingEnvelope(
            body: pairingDataFrame(state: 4, key: nil, error: 2))
        let data = try XCTUnwrap(envelope.pairingData)
        let parsed = try RemotePairingPairingData(tlv: [UInt8](data.bytes))
        XCTAssertEqual(parsed.state, 4)
        XCTAssertNil(parsed.publicKey)
        XCTAssertEqual(parsed.errorCode, 2)
    }

    func testAPublicKeyOfTheWrongLengthIsNotAPublicKey() throws {
        let envelope = try RemotePairingEnvelope(
            body: pairingDataFrame(state: 2, key: Data(repeating: 0x09, count: 31), error: nil))
        let data = try XCTUnwrap(envelope.pairingData)
        do {
            _ = try RemotePairingPairingData(tlv: [UInt8](data.bytes))
            XCTFail("31 bytes is not a Curve25519 public key")
        } catch let error as RemotePairingWireError {
            guard case .malformedPairingData = error else {
                return XCTFail("expected malformed pairing data, got \(error)")
            }
        }
    }

    func testPairingDataWithoutAStateIsRefused() throws {
        do {
            _ = try RemotePairingPairingData(tlv: [0x03, 0x20] + [UInt8](repeating: 9, count: 32))
            XCTFail("the state is what says which message this is")
        } catch let error as RemotePairingWireError {
            guard case .malformedPairingData = error else {
                return XCTFail("expected malformed pairing data, got \(error)")
            }
        }
    }

    func testTruncatedTLVIsRefused() throws {
        do {
            _ = try RemotePairingPairingData(tlv: [0x06, 0x01])
            XCTFail("a length with no value is not a TLV")
        } catch let error as RemotePairingWireError {
            guard case .malformedPairingData = error else {
                return XCTFail("expected malformed pairing data, got \(error)")
            }
        }
    }

    // MARK: - Sequence and origin

    func testTheMonitorAcceptsThePeersFramesInOrder() throws {
        var monitor = RemotePairingSequenceMonitor(peer: .device)
        for sequence in 0...2 {
            let body = Data(
                "{\"originatedBy\":\"device\",\"sequenceNumber\":\(sequence)}".utf8)
            try monitor.accept(try RemotePairingEnvelope(body: body))
        }
        XCTAssertEqual(monitor.lastAccepted, 2)
    }

    func testAReplayedFrameIsRefused() throws {
        var monitor = RemotePairingSequenceMonitor(peer: .device)
        try monitor.accept(
            try RemotePairingEnvelope(
                body: Data("{\"originatedBy\":\"device\",\"sequenceNumber\":0}".utf8)))
        try monitor.accept(
            try RemotePairingEnvelope(
                body: Data("{\"originatedBy\":\"device\",\"sequenceNumber\":1}".utf8)))
        do {
            try monitor.accept(
                try RemotePairingEnvelope(
                    body: Data("{\"originatedBy\":\"device\",\"sequenceNumber\":1}".utf8)))
            XCTFail("a replayed frame is not a new one")
        } catch let error as RemotePairingWireError {
            XCTAssertEqual(error, .unexpectedSequence(expected: 2, actual: 1))
        }
    }

    func testAFrameFromTheWrongSideIsRefused() throws {
        var monitor = RemotePairingSequenceMonitor(peer: .device)
        do {
            try monitor.accept(try RemotePairingHandshakeRequest.envelope(sequenceNumber: 0))
            XCTFail("the host's own frame is not the device's")
        } catch let error as RemotePairingWireError {
            XCTAssertEqual(error, .unexpectedOrigin(expected: "device", actual: "host"))
        }
    }
}
