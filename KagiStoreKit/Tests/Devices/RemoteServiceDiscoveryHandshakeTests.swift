import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteServiceDiscoveryHandshakeTests: XCTestCase {
    func testBuildsHandshakeWithStablePeerIdentityAndVersionProperties() throws {
        let peer = UUID(uuidString: "12345678-1234-5678-9ABC-DEF012345678")!
        let bytes = try RemoteServiceDiscoveryHandshake.makeRequest(peerIdentifier: peer)
        let envelope = try RemoteXPCMessageCodec.decode(bytes)
        XCTAssertEqual(envelope.flags, RemoteServiceDiscoveryHandshake.alwaysSetAndDataFlags)
        XCTAssertEqual(envelope.messageIdentifier, 0)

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
