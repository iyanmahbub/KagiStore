//
//  RemotePairingCDTunnelPacketTransportTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemotePairingCDTunnelPacketTransportTests: XCTestCase {
    private func ipv6Packet(
        payload: Data = Data([0x01, 0x02]),
        nextHeader: UInt8 = 17, hopLimit: UInt8 = 64
    ) -> Data {
        var packet = Data(repeating: 0, count: 40)
        packet[0] = 0x60
        packet[4] = UInt8((payload.count >> 8) & 0xff)
        packet[5] = UInt8(payload.count & 0xff)
        packet[6] = nextHeader
        packet[7] = hopLimit
        packet.replaceSubrange(40..<40, with: payload)
        return packet
    }

    func testValidatesIPv6HeaderAndReturnsMetadata() throws {
        let metadata = try RemotePairingIPv6PacketValidator.validate(
            ipv6Packet(), maximumTransmissionUnit: 1_500)
        XCTAssertEqual(metadata.payloadByteCount, 2)
        XCTAssertEqual(metadata.nextHeader, 17)
        XCTAssertEqual(metadata.hopLimit, 64)
    }

    func testRejectsShortAndNonIPv6Packets() {
        XCTAssertThrowsError(
            try RemotePairingIPv6PacketValidator.validate(
                Data(repeating: 0, count: 39), maximumTransmissionUnit: 1_500))
        var packet = ipv6Packet()
        packet[0] = 0x40
        XCTAssertThrowsError(
            try RemotePairingIPv6PacketValidator.validate(
                packet, maximumTransmissionUnit: 1_500))
    }

    func testRejectsJumbogramsAndMismatchedPayloadLength() {
        var jumbo = ipv6Packet()
        jumbo[4] = 0
        jumbo[5] = 0
        XCTAssertThrowsError(
            try RemotePairingIPv6PacketValidator.validate(
                jumbo, maximumTransmissionUnit: 1_500))

        var mismatch = ipv6Packet()
        mismatch[5] = 9
        XCTAssertThrowsError(
            try RemotePairingIPv6PacketValidator.validate(
                mismatch, maximumTransmissionUnit: 1_500))
    }

    func testRejectsPacketsLargerThanNegotiatedMTU() {
        let packet = ipv6Packet(payload: Data(repeating: 0xaa, count: 1_461))
        XCTAssertThrowsError(
            try RemotePairingIPv6PacketValidator.validate(
                packet, maximumTransmissionUnit: 1_500))
    }

    func testRejectsMTUBelowIPv6Minimum() {
        XCTAssertThrowsError(
            try RemotePairingIPv6PacketValidator.validate(
                ipv6Packet(), maximumTransmissionUnit: 1_279))
    }
}
