//
//  RemotePairingTunnelListenerNegotiatorTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
import XCTest
#if canImport(Network)
@testable import KagiStoreKit

final class RemotePairingTunnelListenerNegotiatorTests: XCTestCase {
    func testCreateListenerRequestUsesAuthenticatedSecretAndTCPTransport() throws {
        let secret = Data((0..<32).map(UInt8.init))
        let data = try RemotePairingTunnelListenerNegotiator.makeCreateListenerRequest(
            sharedSecret: secret)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        let request = try XCTUnwrap(object["request"] as? [String: Any])
        let wrapper = try XCTUnwrap(request["_0"] as? [String: Any])
        let listener = try XCTUnwrap(wrapper["createListener"] as? [String: Any])
        XCTAssertEqual(listener["key"] as? String, secret.base64EncodedString())
        XCTAssertEqual(listener["transportProtocolType"] as? String, "tcp")
    }

    func testCreateListenerRequestCanSelectQUICTransport() throws {
        let secret = Data((0..<32).map(UInt8.init))
        let data = try RemotePairingTunnelListenerNegotiator.makeCreateListenerRequest(
            sharedSecret: secret,
            transportProtocolType: .quic)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        let request = try XCTUnwrap(object["request"] as? [String: Any])
        let wrapper = try XCTUnwrap(request["_0"] as? [String: Any])
        let listener = try XCTUnwrap(wrapper["createListener"] as? [String: Any])
        XCTAssertEqual(listener["key"] as? String, secret.base64EncodedString())
        XCTAssertEqual(listener["transportProtocolType"] as? String, "quic")
    }

    func testCreateListenerRejectsWrongSecretLength() {
        XCTAssertThrowsError(try RemotePairingTunnelListenerNegotiator.makeCreateListenerRequest(
            sharedSecret: Data(repeating: 0, count: 31)))
    }

    func testParsesCompleteListenerResponseAndRetainsDeviceIdentity() throws {
        let publicKey = Data(repeating: 0xA5, count: 65)
        let object: [String: Any] = ["response": ["_1": ["createListener": [
            "port": 49152,
            "deviceRawPublicKey": publicKey.base64EncodedString(),
            "serviceName": "com.apple.coredevice.tunnel"
        ]]]]
        let valid = try JSONSerialization.data(withJSONObject: object)
        let response = try RemotePairingTunnelListenerNegotiator.listenerResponse(from: valid)
        XCTAssertEqual(response.port, 49152)
        XCTAssertEqual(response.deviceRawPublicKey, publicKey)
        XCTAssertEqual(response.serviceName, "com.apple.coredevice.tunnel")
        XCTAssertEqual(try RemotePairingTunnelListenerNegotiator.listenerPort(from: valid), 49152)

        let unrelated = Data(#"{"response":{"_1":{"other":{"port":49152}}}}"#.utf8)
        XCTAssertThrowsError(try RemotePairingTunnelListenerNegotiator.listenerResponse(from: unrelated))
    }

    func testRejectsMissingOrMalformedListenerIdentity() throws {
        let invalid: [[String: Any]] = [
            ["port": 49152, "serviceName": "service"],
            ["port": 49152, "deviceRawPublicKey": "not-base64", "serviceName": "service"],
            ["port": 49152, "deviceRawPublicKey": key, "serviceName": ""],
            ["port": 49152, "deviceRawPublicKey": key, "serviceName": String(repeating: "x", count: 256)]
        ]
        for payload in invalid {
            let data = try JSONSerialization.data(withJSONObject: ["response": ["_1": ["createListener": payload]]])
            XCTAssertThrowsError(try RemotePairingTunnelListenerNegotiator.listenerResponse(from: data))
        }
    }

    func testRejectsZeroOutOfRangeFractionalAndWrongTypePorts() {
        let invalid = [
            #"{"response":{"_1":{"createListener":{"port":0,"deviceRawPublicKey":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=","serviceName":"service"}}}}"#,
            #"{"response":{"_1":{"createListener":{"port":65536,"deviceRawPublicKey":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=","serviceName":"service"}}}}"#,
            #"{"response":{"_1":{"createListener":{"port":12.5,"deviceRawPublicKey":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=","serviceName":"service"}}}}"#,
            #"{"response":{"_1":{"createListener":{"port":"1234","deviceRawPublicKey":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=","serviceName":"service"}}}}"#,
            #"{"response":{"_1":{"createListener":{"deviceRawPublicKey":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=","serviceName":"service"}}}}"#,
            #"not-json",
        ]
        for value in invalid {
            XCTAssertThrowsError(try RemotePairingTunnelListenerNegotiator.listenerPort(
                from: Data(value.utf8)), "accepted invalid response: \(value)")
        }
    }
}
#endif
