//
//  RemoteServiceDiscoveryLockdownCheckinTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
import XCTest

@testable import KagiStoreKit

final class RemoteServiceDiscoveryLockdownCheckinTests: XCTestCase {
    func testCheckinSendsXMLPlistAndRequiresBothReplies() async throws {
        let stream = FakeRSDPlistStream([
            ["Request": "RSDCheckin"],
            ["Request": "StartService"],
        ])
        let client = try RemoteServiceDiscoveryLockdownCheckinClient(
            serviceName: "com.apple.afc", stream: stream)

        try await client.start(escrowBag: Data([0x01, 0x02]))

        let sent = stream.sentData
        XCTAssertEqual(sent.count, 1)
        XCTAssertGreaterThan(sent[0].count, 4)
        let length =
            Int(sent[0][0]) << 24
            | Int(sent[0][1]) << 16
            | Int(sent[0][2]) << 8
            | Int(sent[0][3])
        XCTAssertEqual(length, sent[0].count - 4)

        let object = try PropertyListSerialization.propertyList(
            from: Data(sent[0].dropFirst(4)), options: [], format: nil)
        let request = try XCTUnwrap(object as? [String: Any])
        XCTAssertEqual(request["Label"] as? String, "KagiStore")
        XCTAssertEqual(request["ProtocolVersion"] as? String, "2")
        XCTAssertEqual(request["Request"] as? String, "RSDCheckin")
        XCTAssertEqual(request["EscrowBag"] as? Data, Data([0x01, 0x02]))
    }

    func testUnexpectedCheckinReplyStopsBeforeStartServiceRead() async throws {
        let stream = FakeRSDPlistStream([["Request": "Wrong"]])
        let client = try RemoteServiceDiscoveryLockdownCheckinClient(
            serviceName: "com.apple.afc", stream: stream)

        do {
            try await client.start()
            XCTFail("unexpected check-in reply must fail")
        } catch {
            XCTAssertEqual(
                error as? RemoteServiceDiscoveryLockdownCheckinClient.CheckinError,
                .unexpectedCheckinResponse
            )
        }
        XCTAssertEqual(stream.remainingByteCount, 0)
    }

    func testRSDCheckinDeviceErrorStopsBeforeSecondReply() async throws {
        let stream = FakeRSDPlistStream([
            ["Request": "RSDCheckin", "Error": "PairingDialogResponsePending"]
        ])
        let client = try RemoteServiceDiscoveryLockdownCheckinClient(
            serviceName: "com.apple.afc.shim.remote", stream: stream)
        do {
            try await client.start()
            XCTFail("RSDCheckin error must stop service startup")
        } catch {
            XCTAssertEqual(
                error as? RemoteServiceDiscoveryLockdownCheckinClient.CheckinError,
                .serviceRejected("com.apple.afc.shim.remote: PairingDialogResponsePending")
            )
        }
        XCTAssertEqual(stream.remainingByteCount, 0)
    }

    func testDeviceStartServiceErrorIsPreserved() async throws {
        let stream = FakeRSDPlistStream([
            ["Request": "RSDCheckin"],
            ["Request": "StartService", "Error": "ServiceProhibited"],
        ])
        let client = try RemoteServiceDiscoveryLockdownCheckinClient(
            serviceName: "com.apple.afc", stream: stream)

        do {
            try await client.start()
            XCTFail("device service rejection must fail")
        } catch {
            XCTAssertEqual(
                error as? RemoteServiceDiscoveryLockdownCheckinClient.CheckinError,
                .serviceRejected("com.apple.afc: ServiceProhibited")
            )
        }
    }

    func testEmptyEscrowBagIsRejectedBeforeNetworkWrite() async throws {
        let stream = FakeRSDPlistStream([
            ["Request": "RSDCheckin"],
            ["Request": "StartService"],
        ])
        let client = try RemoteServiceDiscoveryLockdownCheckinClient(
            serviceName: "com.apple.afc", stream: stream)

        do {
            try await client.start(escrowBag: Data())
            XCTFail("empty escrow bag must be rejected")
        } catch {
            XCTAssertEqual(
                error as? RemoteServiceDiscoveryLockdownCheckinClient.CheckinError,
                .invalidEscrowBag
            )
        }
        XCTAssertTrue(stream.sentData.isEmpty)
    }
}

private final class FakeRSDPlistStream: AFCStreamConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var incoming = Data()
    private var sent: [Data] = []

    init(_ replies: [[String: Any]]) {
        for reply in replies {
            let payload =
                (try? PropertyListSerialization.data(
                    fromPropertyList: reply, format: .xml, options: 0)) ?? Data()
            let length = UInt32(payload.count)
            incoming.append(contentsOf: [
                UInt8((length >> 24) & 0xff),
                UInt8((length >> 16) & 0xff),
                UInt8((length >> 8) & 0xff),
                UInt8(length & 0xff),
            ])
            incoming.append(payload)
        }
    }

    var sentData: [Data] {
        return lock.withLock { sent }
    }

    var remainingByteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return incoming.count
    }

    func send(_ data: Data) async throws {
        lock.withLock { sent.append(data) }
    }

    func receive(count: Int) async throws -> Data {
        try lock.withLock {
            guard count > 0, incoming.count >= count else {
                throw AFCError.connectionClosed
            }
            let result = Data(incoming.prefix(count))
            incoming.removeFirst(count)
            return result
        }
    }
}
