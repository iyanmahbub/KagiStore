//
//  RemoteServiceDiscoveryHandshakeTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteServiceDiscoveryHandshakeTests: XCTestCase {
    func testBuildsHandshakeWithStablePeerIdentityAndVersionProperties() throws {
        let peer = UUID(uuidString: "12345678-1234-5678-9ABC-DEF012345678")!
        let bytes = try RemoteServiceDiscoveryHandshake.makeRequest(peerIdentifier: peer)
        let envelope = try RemoteXPCMessageCodec.decode(bytes)
        XCTAssertEqual(envelope.flags, RemoteServiceDiscoveryHandshake.alwaysSetAndDataFlags)
        XCTAssertEqual(envelope.messageIdentifier, 1)

        let object = try RemoteXPCObjectCodec.decode(envelope.body)
        guard case .dictionary(let root) = object else {
            return XCTFail("Expected RSD handshake dictionary")
        }
        XCTAssertEqual(root["MessageType"], .string("Handshake"))
        XCTAssertEqual(root["MessagingProtocolVersion"], .uint64(7))
        XCTAssertEqual(root["UUID"], .uuid(peer))
        XCTAssertEqual(root["Properties"], .dictionary([
            "RemoteXPCVersionFlags": .uint64(0x0100_0000_0000_0006),
            "SensitivePropertiesVisible": .bool(true)
        ]))
        XCTAssertEqual(root["Services"], .dictionary([:]))
    }

    func testRejectsInvalidProtocolVersionAndZeroVersionFlags() {
        let peer = UUID()
        XCTAssertThrowsError(
            try RemoteServiceDiscoveryHandshake.makeRequest(
                peerIdentifier: peer, messagingProtocolVersion: 0))
        XCTAssertThrowsError(
            try RemoteServiceDiscoveryHandshake.makeRequest(
                peerIdentifier: peer, remoteXPCVersionFlags: 0))
    }

    func testHandshakeResponseCanBeParsedByTheNativeCataloguePath() throws {
        let peer = UUID()
        let request = try RemoteServiceDiscoveryHandshake.makeRequest(peerIdentifier: peer)
        let envelope = try RemoteXPCMessageCodec.decode(request)
        let catalogue = try RemoteServiceDiscoveryCatalogue.decodeHandshakeObject(envelope.body)
        XCTAssertEqual(catalogue.messagingProtocolVersion, 7)
        XCTAssertEqual(catalogue.peerUUID, peer)
        XCTAssertTrue(catalogue.services.isEmpty)
    }
}


    func testHTTP2BootstrapHasProtocolRequiredFrameOrdering() throws {
        let bytes = try RemoteXPCHTTP2BootstrapSequence.makeInitialBytes()
        XCTAssertTrue(bytes.starts(with: RemoteXPCHTTP2BootstrapSequence.clientPreface))

        var decoder = RemoteXPCHTTP2FrameCodec()
        try decoder.append(Data(bytes.dropFirst(
            RemoteXPCHTTP2BootstrapSequence.clientPreface.count
        )))
        var frames: [RemoteXPCHTTP2Frame] = []
        while let frame = try decoder.nextFrame(maximumFrameSize: 16_384) {
            frames.append(frame)
        }

        XCTAssertEqual(frames.map(\.type), [0x4, 0x8, 0x1, 0x0, 0x1, 0x0, 0x0])
        XCTAssertEqual(frames.map(\.streamIdentifier), [0, 0, 1, 1, 3, 1, 3])
        XCTAssertEqual(frames[2].flags, 0x4)
        XCTAssertEqual(frames[4].flags, 0x4)
        XCTAssertEqual(frames[3].payload.count, 24)
        XCTAssertEqual(frames[5].payload.count, 24)
        XCTAssertEqual(frames[6].payload.count, 24)

        let settings = try XCTUnwrap(RemoteXPCHTTP2Settings.decode(frames[0]))
        XCTAssertEqual(settings.maximumConcurrentStreams, 100)
        XCTAssertEqual(settings.initialWindowSize, 16 * 1_024 * 1_024)
        XCTAssertEqual(try RemoteXPCHTTP2WindowUpdate.decode(frames[1]).increment,
            16 * 1_024 * 1_024 - 65_535)
    }

    func testBootstrapRejectsInvalidHTTP2WindowAndStreamLimits() {
        XCTAssertThrowsError(try RemoteXPCHTTP2BootstrapSequence.makeInitialBytes(
            maximumConcurrentStreams: 0))
        XCTAssertThrowsError(try RemoteXPCHTTP2BootstrapSequence.makeInitialBytes(
            initialStreamWindow: 65_534))
        XCTAssertThrowsError(try RemoteXPCHTTP2BootstrapSequence.makeInitialBytes(
            initialStreamWindow: 0x8000_0000))
    }

    func testDeviceHandshakeStartsAtFirstPostBootstrapMessageIdentifier() throws {
        let peer = UUID(uuidString: "12345678-1234-5678-9ABC-DEF012345678")!
        let bytes = try RemoteXPCHTTP2BootstrapSequence.makeDeviceHandshakeMessage(
            peerIdentifier: peer)
        let envelope = try RemoteXPCMessageCodec.decode(bytes)
        XCTAssertEqual(envelope.messageIdentifier, 1)
        XCTAssertEqual(envelope.flags, 0x101)
    }
