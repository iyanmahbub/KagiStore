//
//  RemoteXPCHTTP2ConnectionMachineTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteXPCHTTP2ConnectionMachineTests: XCTestCase {
    func testInitialSettingsDisablesPushAndBoundsStreams() throws {
        let frame = try RemoteXPCHTTP2ConnectionMachine.initialSettingsFrame(
            initialWindowSize: 1_048_576, maximumConcurrentStreams: 12)
        XCTAssertEqual(frame.type, 0x4)
        XCTAssertEqual(frame.streamIdentifier, 0)
        XCTAssertEqual(try RemoteXPCHTTP2Settings.decode(frame)?.enablePush, false)
        XCTAssertEqual(try RemoteXPCHTTP2Settings.decode(frame)?.maximumConcurrentStreams, 12)
        XCTAssertEqual(try RemoteXPCHTTP2Settings.decode(frame)?.initialWindowSize, 1_048_576)
    }

    func testFirstPeerFrameMustBeSettings() {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        XCTAssertThrowsError(
            try machine.receive(
                RemoteXPCHTTP2Frame(
                    type: 0x6, flags: 0, streamIdentifier: 0, payload: Data(repeating: 0, count: 8))))
    }

    func testPeerSettingsActivatesConnectionAndAckConsumesOutstandingSettings() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.noteLocalSettingsSent()
        let settings = RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data())
        try machine.receive(settings)
        XCTAssertEqual(machine.state, .active)
        let ack = RemoteXPCHTTP2Frame(type: 0x4, flags: 1, streamIdentifier: 0, payload: Data())
        try machine.receive(ack)
        XCTAssertEqual(machine.pendingSettingsAcknowledgements, 0)
        XCTAssertEqual(machine.pendingSettingsReplies, 1)
        XCTAssertEqual(machine.takeSettingsAcknowledgement()?.flags, 1)
        XCTAssertEqual(machine.pendingSettingsReplies, 0)
        XCTAssertThrowsError(try machine.receive(ack))
    }

    func testPingAcknowledgementMustMatchOutstandingOpaqueData() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        let payload = Data([1, 2, 3, 4, 5, 6, 7, 8])
        try machine.notePingSent(payload)
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x6, flags: 1, streamIdentifier: 0, payload: payload))
        XCTAssertTrue(machine.pendingPingAcknowledgements.isEmpty)
        XCTAssertThrowsError(
            try machine.receive(RemoteXPCHTTP2Frame(type: 0x6, flags: 1, streamIdentifier: 0, payload: payload)))
    }

    func testPeerPingQueuesMatchingAcknowledgementFrame() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        let payload = Data([8, 7, 6, 5, 4, 3, 2, 1])
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x6, flags: 0, streamIdentifier: 0, payload: payload))
        let acknowledgement = machine.takePingAcknowledgement()
        XCTAssertEqual(acknowledgement?.type, 0x6)
        XCTAssertEqual(acknowledgement?.flags, 1)
        XCTAssertEqual(acknowledgement?.payload, payload)
    }

    func testGoAwayMovesConnectionIntoDrainingState() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        let payload = Data([0, 0, 0, 3, 0, 0, 0, 0])
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x7, flags: 0, streamIdentifier: 0, payload: payload))
        XCTAssertEqual(machine.state, .draining(lastStreamIdentifier: 3, errorCode: 0))
    }

    func testGoAwayWithErrorIsSurfaced() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        let payload = Data([0, 0, 0, 1, 0, 0, 0, 2])
        XCTAssertThrowsError(
            try machine.receive(RemoteXPCHTTP2Frame(type: 0x7, flags: 0, streamIdentifier: 0, payload: payload)))
    }

    func testHeaderBlockContinuationMustMatchStreamAndComplete() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        try machine.openClientStream(1)
        try machine.receive(
            RemoteXPCHTTP2Frame(type: 0x1, flags: 0, streamIdentifier: 1, payload: Data([0x82, 0x86])))
        XCTAssertEqual(machine.pendingHeaderBlockStreamIdentifier, 1)
        XCTAssertThrowsError(
            try machine.receive(RemoteXPCHTTP2Frame(type: 0x9, flags: 0x4, streamIdentifier: 3, payload: Data([0x84]))))
        try machine.receive(
            RemoteXPCHTTP2Frame(type: 0x9, flags: 0x4, streamIdentifier: 1, payload: Data([0x84])))
        let block = try XCTUnwrap(machine.takeCompletedHeaderBlock())
        XCTAssertEqual(block.streamIdentifier, 1)
        XCTAssertEqual(block.fragment, Data([0x82, 0x86, 0x84]))
        XCTAssertNil(machine.pendingHeaderBlockStreamIdentifier)
    }

    func testCompletedHeaderBlockCanBeDecodedThroughConnectionMachine() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        try machine.openClientStream(1)
        try machine.receive(
            RemoteXPCHTTP2Frame(
                type: 0x1, flags: 0x4, streamIdentifier: 1, payload: Data([0x82, 0x86])))
        var decoder = RemoteXPCHPACKDecoder()
        let decoded = try XCTUnwrap(machine.decodeNextHeaderBlock(using: &decoder))
        XCTAssertEqual(decoded.streamIdentifier, 1)
        XCTAssertEqual(
            decoded.fields,
            [
                .init(name: ":method", value: "GET"),
                .init(name: ":scheme", value: "http"),
            ])
        XCTAssertFalse(decoded.endsStream)
        XCTAssertNil(try machine.decodeNextHeaderBlock(using: &decoder))
    }

    func testHPACKFailureClosesConnectionAndDiscardsQueuedBlocks() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        try machine.openClientStream(1)
        try machine.receive(
            RemoteXPCHTTP2Frame(
                type: 0x1, flags: 0x4, streamIdentifier: 1, payload: Data([0x00, 0x81, 0xff])))
        var decoder = RemoteXPCHPACKDecoder()
        XCTAssertThrowsError(try machine.decodeNextHeaderBlock(using: &decoder))
        XCTAssertEqual(machine.state, .closed)
        XCTAssertTrue(machine.completedHeaderBlocks.isEmpty)
    }

    func testReceiveWindowReplenishmentBuildsMatchingWindowUpdate() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        let update = try machine.makeWindowUpdateFrame(
            streamIdentifier: 0, byteCount: 983_041)
        XCTAssertEqual(update.type, 0x8)
        XCTAssertEqual(update.streamIdentifier, 0)
        XCTAssertEqual(
            try RemoteXPCHTTP2WindowUpdate.decode(update).increment,
            983_041)
        XCTAssertEqual(machine.flowControl.connectionReceiveWindow, 1_048_576)
    }

    func testDataConsumesConnectionAndStreamFlowControl() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        try machine.openClientStream(1)
        try machine.receive(
            RemoteXPCHTTP2Frame(
                type: 0x1, flags: 0x4, streamIdentifier: 1, payload: Data([0x88])))
        let payload = Data(repeating: 0x41, count: 10)
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x0, flags: 0, streamIdentifier: 1, payload: payload))
        XCTAssertEqual(machine.flowControl.connectionReceiveWindow, 65_525)
        XCTAssertEqual(machine.flowControl.receiveWindow(for: 1), 1_048_566)
    }

    func testDataPayloadIsQueuedWithoutPaddingAndDrainedInOrder() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        try machine.openClientStream(1)
        try machine.receive(
            RemoteXPCHTTP2Frame(
                type: 0x1, flags: 0x4, streamIdentifier: 1, payload: Data([0x88])))
        let bytes = Data([0x41, 0x42, 0x43])
        try machine.receive(
            RemoteXPCHTTP2Frame(
                type: 0x0, flags: 0x1, streamIdentifier: 1, payload: bytes))
        XCTAssertEqual(machine.queuedDataByteCount, 3)
        let queued = try XCTUnwrap(machine.takeCompletedDataFrame())
        XCTAssertEqual(queued.streamIdentifier, 1)
        XCTAssertEqual(queued.payload, bytes)
        XCTAssertTrue(queued.endsStream)
        XCTAssertEqual(machine.queuedDataByteCount, 0)
    }

    func testPaddedDataExposesOnlyApplicationBytes() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        try machine.openClientStream(1)
        try machine.receive(
            RemoteXPCHTTP2Frame(
                type: 0x1, flags: 0x4, streamIdentifier: 1, payload: Data([0x88])))
        try machine.receive(
            RemoteXPCHTTP2Frame(
                type: 0x0, flags: 0x8, streamIdentifier: 1, payload: Data([2, 0x41, 0x42, 0, 0])))
        let queued = try XCTUnwrap(machine.takeCompletedDataFrame())
        XCTAssertEqual(queued.payload, Data([0x41, 0x42]))
    }

    func testResetDiscardsQueuedDataAndReleasesQueueBudget() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        try machine.openClientStream(1)
        try machine.receive(
            RemoteXPCHTTP2Frame(
                type: 0x1, flags: 0x4, streamIdentifier: 1, payload: Data([0x88])))
        try machine.receive(
            RemoteXPCHTTP2Frame(
                type: 0x0, flags: 0, streamIdentifier: 1, payload: Data([1, 2, 3])))
        try machine.receive(
            RemoteXPCHTTP2Frame(
                type: 0x3, flags: 0, streamIdentifier: 1, payload: Data([0, 0, 0, 8])))
        XCTAssertTrue(machine.completedDataFrames.isEmpty)
        XCTAssertEqual(machine.queuedDataByteCount, 0)
    }

    func testPushPromiseIsRejectedAndUnknownFramesIgnored() throws {
        var machine = RemoteXPCHTTP2ConnectionMachine()
        try machine.receive(RemoteXPCHTTP2Frame(type: 0x4, flags: 0, streamIdentifier: 0, payload: Data()))
        XCTAssertThrowsError(
            try machine.receive(RemoteXPCHTTP2Frame(type: 0x5, flags: 0, streamIdentifier: 1, payload: Data())))
        try machine.receive(RemoteXPCHTTP2Frame(type: 0xfe, flags: 0xff, streamIdentifier: 0, payload: Data([1])))
    }
}
