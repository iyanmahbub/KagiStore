//
//  RemoteServiceDiscoveryCatalogueTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteServiceDiscoveryCatalogueTests: XCTestCase {
    private func payload(
        _ services: String = #"""
        {
          "com.apple.example.remote": {
            "Entitlement": "com.apple.example",
            "Port": "52286",
            "Properties": { "ServiceVersion": 2, "UsesRemoteXPC": true }
          },
          "com.apple.example.lockdown": {
            "Port": 52287,
            "Properties": { "UsesRemoteXPC": false }
          }
        }
        """#
    ) -> Data {
        Data(
            """
            {
              "MessageType": "Handshake",
              "MessagingProtocolVersion": 3,
              "UUID": "1d701c76-cf8e-45c7-a6c9-d794ee85411c",
              "Properties": { "ProductType": "iPhone15,3", "OSVersion": "17.0" },
              "Services": \(services)
            }
            """.utf8)
    }

    func testDecodesNativeRemoteXPCHandshakeObject() throws {
        let handshake = RemoteXPCValue.dictionary([
            "MessageType": .string("Handshake"),
            "MessagingProtocolVersion": .uint64(3),
            "UUID": .string("1d701c76-cf8e-45c7-a6c9-d794ee85411c"),
            "Properties": .dictionary([
                "ProductType": .string("iPhone15,3"),
                "OSVersion": .string("17.0"),
            ]),
            "Services": .dictionary([
                "com.apple.example.remote": .dictionary([
                    "Entitlement": .string("com.apple.example"),
                    "Port": .string("52286"),
                    "Properties": .dictionary([
                        "ServiceVersion": .uint64(2),
                        "UsesRemoteXPC": .bool(true),
                    ]),
                ])
            ]),
        ])
        let bytes = try RemoteXPCObjectCodec.encode(handshake)
        let catalogue = try RemoteServiceDiscoveryCatalogue.decodeHandshakeObject(bytes)
        XCTAssertEqual(catalogue.messagingProtocolVersion, 3)
        XCTAssertEqual(catalogue.property(named: "ProductType")?.stringValue, "iPhone15,3")
        XCTAssertEqual(catalogue.service(named: "com.apple.example.remote")?.port, 52286)
        XCTAssertEqual(catalogue.service(named: "com.apple.example.remote")?.transport, .remoteXPC)
    }

    func testRejectsBinaryValuesInJSONShapedRSDProperties() throws {
        let handshake = RemoteXPCValue.dictionary([
            "MessageType": .string("Handshake"),
            "MessagingProtocolVersion": .uint64(3),
            "Properties": .dictionary(["opaque": .data(Data([1, 2, 3]))]),
            "Services": .dictionary([:]),
        ])
        let bytes = try RemoteXPCObjectCodec.encode(handshake)
        XCTAssertThrowsError(try RemoteServiceDiscoveryCatalogue.decodeHandshakeObject(bytes))
    }

    func testDecodesDevicePropertiesAndBothAdvertisedServiceTransports() throws {
        let catalogue = try RemoteServiceDiscoveryCatalogue.decodeHandshakePayload(payload())
        XCTAssertEqual(catalogue.messagingProtocolVersion, 3)
        XCTAssertEqual(
            catalogue.peerUUID?.uuidString.lowercased(),
            "1d701c76-cf8e-45c7-a6c9-d794ee85411c")
        XCTAssertEqual(catalogue.property(named: "ProductType")?.stringValue, "iPhone15,3")
        XCTAssertEqual(catalogue.service(named: "com.apple.example.remote")?.port, 52286)
        XCTAssertEqual(catalogue.service(named: "com.apple.example.remote")?.transport, .remoteXPC)
        XCTAssertEqual(catalogue.service(named: "com.apple.example.remote")?.serviceVersion, 2)
        XCTAssertEqual(catalogue.service(named: "com.apple.example.remote")?.entitlement, "com.apple.example")
        XCTAssertEqual(catalogue.service(named: "com.apple.example.lockdown")?.transport, .lockdown)
        XCTAssertNil(catalogue.service(named: "com.apple.not-advertised"))
    }

    func testRejectsWrongMessageTypeAndMalformedPayload() {
        let wrongType = Data(#"{"MessageType":"NotHandshake"}"#.utf8)
        XCTAssertThrowsError(try RemoteServiceDiscoveryCatalogue.decodeHandshakePayload(wrongType)) {
            XCTAssertEqual($0 as? RemoteServiceDiscoveryCatalogue.CatalogueError, .unexpectedMessageType)
        }
        XCTAssertThrowsError(try RemoteServiceDiscoveryCatalogue.decodeHandshakePayload(Data("{".utf8))) {
            XCTAssertEqual($0 as? RemoteServiceDiscoveryCatalogue.CatalogueError, .malformedPayload)
        }
    }

    func testRejectsMissingPropertiesAndServices() {
        let missingProperties = Data(#"{"MessageType":"Handshake","MessagingProtocolVersion":3,"Services":{}}"#.utf8)
        XCTAssertThrowsError(try RemoteServiceDiscoveryCatalogue.decodeHandshakePayload(missingProperties)) {
            XCTAssertEqual($0 as? RemoteServiceDiscoveryCatalogue.CatalogueError, .missingProperties)
        }
        let missingServices = Data(#"{"MessageType":"Handshake","MessagingProtocolVersion":3,"Properties":{"OSVersion":"17"}}"#.utf8)
        XCTAssertThrowsError(try RemoteServiceDiscoveryCatalogue.decodeHandshakePayload(missingServices)) {
            XCTAssertEqual($0 as? RemoteServiceDiscoveryCatalogue.CatalogueError, .missingServices)
        }
    }

    func testRejectsInvalidPortsAndMalformedServiceMetadata() {
        let invalidPort = #"{"svc":{"Port":"70000"}}"#
        XCTAssertThrowsError(try RemoteServiceDiscoveryCatalogue.decodeHandshakePayload(payload(invalidPort))) {
            XCTAssertEqual($0 as? RemoteServiceDiscoveryCatalogue.CatalogueError, .invalidServicePort("svc"))
        }
        let invalidTransport = #"{"svc":{"Port":"1234","Properties":{"UsesRemoteXPC":"yes"}}}"#
        XCTAssertThrowsError(try RemoteServiceDiscoveryCatalogue.decodeHandshakePayload(payload(invalidTransport))) {
            XCTAssertEqual($0 as? RemoteServiceDiscoveryCatalogue.CatalogueError, .invalidServiceProperties("svc"))
        }
    }

    func testRejectsUnsupportedProtocolVersion() {
        let data = Data(#"{"MessageType":"Handshake","MessagingProtocolVersion":0,"Properties":{"OSVersion":"17"},"Services":{}}"#.utf8)
        XCTAssertThrowsError(try RemoteServiceDiscoveryCatalogue.decodeHandshakePayload(data)) {
            XCTAssertEqual($0 as? RemoteServiceDiscoveryCatalogue.CatalogueError, .unsupportedMessagingProtocolVersion)
        }
    }
    func testRejectsServiceNamesContainingNullBytes() {
        let invalidServices = #"{ "bad\\u0000name": { "Port": 1234 } }"#
        XCTAssertThrowsError(
            try RemoteServiceDiscoveryCatalogue.decodeHandshakePayload(payload(invalidServices))
        ) {
            XCTAssertEqual(
                $0 as? RemoteServiceDiscoveryCatalogue.CatalogueError,
                .invalidServiceName
            )
        }
    }

}
