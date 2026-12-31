//
//  RemoteXPCHTTP2FlowControlTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteXPCHTTP2FlowControlTests: XCTestCase {
    func testInitialWindowsAndClientStreamRegistration() throws {
        var flow = RemoteXPCHTTP2FlowControl()
        XCTAssertEqual(flow.connectionSendWindow, 65_535)
        XCTAssertEqual(flow.connectionReceiveWindow, 65_535)
        try flow.openClientStream(1)
        XCTAssertEqual(flow.sendWindow(for: 1), 65_535)
        XCTAssertEqual(flow.receiveWindow(for: 1), 65_535)
        XCTAssertThrowsError(try flow.openClientStream(1))
        XCTAssertThrowsError(try flow.openClientStream(2))
    }

    func testPeerInitialWindowSettingAppliesDeltaToExistingStreams() throws {
        var flow = RemoteXPCHTTP2FlowControl()
        try flow.openClientStream(1)
        try flow.openClientStream(3)
        var settings = RemoteXPCHTTP2Settings()
        settings.initialWindowSize = 32_768
        try flow.applyPeerSettings(settings)
        XCTAssertEqual(flow.sendWindow(for: 1), 32_768)
        XCTAssertEqual(flow.sendWindow(for: 3), 32_768)
        XCTAssertEqual(flow.receiveWindow(for: 1), 65_535)
    }

    func testNegativeSendWindowAfterPeerDecreaseCanBeRecovered() throws {
        var flow = RemoteXPCHTTP2FlowControl()
        try flow.openClientStream(1)
        try flow.consumeSendCredit(stream: 1, byteCount: 50_000)
        var settings = RemoteXPCHTTP2Settings()
        settings.initialWindowSize = 10_000
        try flow.applyPeerSettings(settings)
        XCTAssertEqual(flow.sendWindow(for: 1), -40_000)
        XCTAssertThrowsError(try flow.consumeSendCredit(stream: 1, byteCount: 1))
        try flow.applyWindowUpdate(
            RemoteXPCHTTP2WindowUpdate(streamIdentifier: 1, increment: 40_001))
        XCTAssertEqual(flow.sendWindow(for: 1), 1)
        try flow.consumeSendCredit(stream: 1, byteCount: 1)
    }

    func testConnectionAndStreamWindowsAreBothEnforced() throws {
        var flow = RemoteXPCHTTP2FlowControl()
        try flow.openClientStream(1)
        try flow.consumeSendCredit(stream: 1, byteCount: 65_000)
        XCTAssertThrowsError(try flow.consumeSendCredit(stream: 1, byteCount: 600))
        try flow.applyWindowUpdate(
            RemoteXPCHTTP2WindowUpdate(streamIdentifier: 0, increment: 1_000))
        XCTAssertThrowsError(try flow.consumeSendCredit(stream: 1, byteCount: 600))
    }

    func testReceiveCreditMustBeExplicitlyReplenished() throws {
        var flow = RemoteXPCHTTP2FlowControl()
        try flow.openClientStream(1)
        try flow.consumeReceiveCredit(stream: 1, byteCount: 65_000)
        XCTAssertThrowsError(try flow.consumeReceiveCredit(stream: 1, byteCount: 600))
        XCTAssertEqual(try flow.replenishReceiveCredit(stream: 1, byteCount: 1_000), 1_000)
        try flow.consumeReceiveCredit(stream: 1, byteCount: 600)
    }

    func testWindowOverflowAndClosedStreamAreRejected() throws {
        var flow = RemoteXPCHTTP2FlowControl()
        try flow.openClientStream(1)
        XCTAssertThrowsError(
            try flow.applyWindowUpdate(
                RemoteXPCHTTP2WindowUpdate(streamIdentifier: 0, increment: 0x7fff_ffff)))
        try flow.closeStream(1)
        XCTAssertThrowsError(try flow.consumeSendCredit(stream: 1, byteCount: 1))
    }

    func testPeerMaximumFrameSizeIsTracked() throws {
        var flow = RemoteXPCHTTP2FlowControl()
        var settings = RemoteXPCHTTP2Settings()
        settings.maximumFrameSize = 32_768
        try flow.applyPeerSettings(settings)
        XCTAssertEqual(flow.peerMaximumFrameSize, 32_768)
    }
}
