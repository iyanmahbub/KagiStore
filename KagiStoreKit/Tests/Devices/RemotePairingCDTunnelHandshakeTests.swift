//
//  RemotePairingCDTunnelHandshakeTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

#if canImport(Network) && canImport(Security)
    final class RemotePairingCDTunnelHandshakeTests: XCTestCase {
        private func responseBody(
            clientAddress: String = "fd00::1",
            netmask: String = "ffff:ffff:ffff:ffff::",
            mtu: Int = 16000,
            serverAddress: String = "fd00::2",
            port: Int = 58783
        ) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "clientParameters": [
                    "address": clientAddress,
                    "netmask": netmask,
                    "mtu": mtu,
                ],
                "serverAddress": serverAddress,
                "serverRSDPort": port,
            ])
        }

        private final class FakeTunnel: RemotePairingPSKTunnel, @unchecked Sendable {
            let response: Data
            private let lock = NSLock()
            private(set) var sent: Data?
            private(set) var cancelled = false

            init(response: Data) { self.response = response }

            func connect(timeout: TimeInterval, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
                completion(.success(()))
            }

            func send(_ data: Data, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
                lock.lock()
                sent = data
                lock.unlock()
                completion(.success(()))
            }

            func receive(maximumLength: Int, completion: @escaping @Sendable (Result<Data, Error>) -> Void) {
                completion(.success(response))
            }

            func cancel() {
                lock.lock()
                cancelled = true
                lock.unlock()
            }
        }

        func testRequestUsesCDTunnelMagicBigEndianLengthAndExpectedHandshakeFields() throws {
            let frame = try RemotePairingCDTunnelCodec.makeClientHandshakeRequest()
            XCTAssertEqual(Data(frame.prefix(8)), Data("CDTunnel".utf8))
            let length = (Int(frame[8]) << 8) | Int(frame[9])
            XCTAssertEqual(length, frame.count - 10)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(frame.dropFirst(10))) as? [String: Any])
            XCTAssertEqual(body["type"] as? String, "clientHandshakeRequest")
            XCTAssertEqual(body["mtu"] as? Int, 16000)
        }

        func testRejectsOutOfRangeMTU() {
            XCTAssertThrowsError(try RemotePairingCDTunnelCodec.makeClientHandshakeRequest(mtu: 1279))
            XCTAssertThrowsError(try RemotePairingCDTunnelCodec.makeClientHandshakeRequest(mtu: 65536))
        }

        func testIncrementalDecoderHandlesFragmentationAndPreservesFollowingBytes() throws {
            let frame = try RemotePairingCDTunnelCodec.frame(body: responseBody())
            var decoder = RemotePairingCDTunnelFrameDecoder()
            try decoder.append(Data(frame.prefix(5)))
            XCTAssertNil(try decoder.nextBody())
            try decoder.append(Data(frame.dropFirst(5)) + Data([0x60, 0x00, 0x00]))
            let body = try XCTUnwrap(decoder.nextBody())
            XCTAssertNoThrow(try RemotePairingCDTunnelCodec.decodeHandshakeResponse(body))
            XCTAssertEqual(decoder.remainingBytes, Data([0x60, 0x00, 0x00]))
        }

        func testDecoderRejectsBadMagicAndZeroLength() throws {
            var badMagic = RemotePairingCDTunnelFrameDecoder()
            try badMagic.append(Data("NotTunnel".utf8) + Data([0, 1, 0x7B]))
            XCTAssertThrowsError(try badMagic.nextBody()) {
                XCTAssertEqual($0 as? RemotePairingCDTunnelFrameDecoder.DecoderError, .invalidMagic)
            }
            var zeroLength = RemotePairingCDTunnelFrameDecoder()
            try zeroLength.append(Data("CDTunnel".utf8) + Data([0, 0]))
            XCTAssertThrowsError(try zeroLength.nextBody()) {
                XCTAssertEqual($0 as? RemotePairingCDTunnelFrameDecoder.DecoderError, .invalidLength)
            }
        }

        func testDecoderPoisonsAfterBufferLimitExceeded() throws {
            var decoder = RemotePairingCDTunnelFrameDecoder()
            XCTAssertThrowsError(
                try decoder.append(
                    Data(
                        repeating: 0, count: RemotePairingCDTunnelFrameDecoder.maximumBufferedByteCount + 1
                    ))
            ) {
                XCTAssertEqual($0 as? RemotePairingCDTunnelFrameDecoder.DecoderError, .bufferLimitExceeded)
            }
            XCTAssertThrowsError(try decoder.nextBody()) {
                XCTAssertEqual($0 as? RemotePairingCDTunnelFrameDecoder.DecoderError, .poisoned)
            }
        }

        func testDecodesNegotiatedIPv6AddressesMTUAndRSDPort() throws {
            let info = try RemotePairingCDTunnelCodec.decodeHandshakeResponse(responseBody())
            XCTAssertEqual(info.clientAddress, "fd00::1")
            XCTAssertEqual(info.clientNetmask, "ffff:ffff:ffff:ffff::")
            XCTAssertEqual(info.clientMTU, 16000)
            XCTAssertEqual(info.serverAddress, "fd00::2")
            XCTAssertEqual(info.serverRSDPort, 58783)
        }

        func testRejectsInvalidIPv6AddressNetmaskAndRSDPort() throws {
            XCTAssertThrowsError(
                try RemotePairingCDTunnelCodec.decodeHandshakeResponse(
                    responseBody(clientAddress: "not-ipv6")))
            XCTAssertThrowsError(
                try RemotePairingCDTunnelCodec.decodeHandshakeResponse(
                    responseBody(netmask: "ffff:0fff::")))
            XCTAssertThrowsError(
                try RemotePairingCDTunnelCodec.decodeHandshakeResponse(
                    responseBody(port: 65536)))
        }

        func testHandshakeClientSendsRequestAndReturnsValidatedTunnelInfo() throws {
            let response = try RemotePairingCDTunnelCodec.frame(body: responseBody()) + Data([0x60, 0x00])
            let tunnel = FakeTunnel(response: response)
            let client = RemotePairingCDTunnelHandshakeClient(tunnel: tunnel)
            let completed = expectation(description: "CDTunnel handshake")
            client.start { result in
                let info = try? result.get()
                XCTAssertEqual(info?.serverRSDPort, 58783)
                completed.fulfill()
            }
            wait(for: [completed], timeout: 1)
            XCTAssertEqual(Data(tunnel.sent?.prefix(8) ?? Data()), Data("CDTunnel".utf8))
            XCTAssertEqual(client.trailingBytes, Data([0x60, 0x00]))
            XCTAssertFalse(tunnel.cancelled)
        }
    }
#endif
